module Buddy
  # Notes taken out loud: a hands-free session told to "take notes" keeps
  # everything said after it, for minutes or hours, instead of sending each
  # pause to Buddy as a message. When the session ends, the whole lot is
  # summarized into one reply.
  #
  # The notes are one outbound message in the thread, written as they're said,
  # so the person can watch them build up and nothing is lost if the phone dies
  # halfway. Each line keeps the time it was said. Nothing is dispatched until
  # `finish!`: a turn per sentence would cost a model call each, and answer
  # each one.
  #
  # A session is identified by the id every spoken message carries under
  # `voice` (see voice/session.js), so the notes are found by it and a page
  # that switched threads still finishes the right ones.
  #
  # The summary is written a batch at a time, as a running summary: each pass
  # is given the summary so far and the next stretch of notes, and writes the
  # whole summary again with that stretch worked in. Something said in two
  # batches lands in it once, and notes of any length fit, since no pass sees
  # more than one batch of transcript. Each pass's draft is kept on the notes,
  # so a retry carries on from the last one rather than starting over.
  #
  # Once the summary is in, the notes bubble goes away and the summary carries
  # `notes_id`, which is what its "Raw notes" button opens.
  #
  # Everything heard is kept, whatever else fails. Each pause is one line
  # holding the words exactly as the recognizer gave them; who said which part
  # is kept beside them (`runs`), never in place of them, so a wrong guess
  # about speakers costs no words. A line taken back is marked rather than
  # removed, and a line that reaches the server after its notes ended still
  # lands in them, so Raw notes always has all of it.
  #
  # The `style` is what was said to start them: plain notes, a meeting, or an
  # interview. Taken in the app, a meeting or interview has each line labeled
  # with who said it, told apart by voice ("Speaker 2"), and is summarized as
  # one. An interview also gets tips from Buddy while it's going
  # (Buddy::InterviewTips), and once the recording is read it becomes a
  # transcript of its own, read for how it went (Transcripts::FromInterview).
  #
  # On the Mac, notes can be a call: the app asks when another app starts
  # using the mic, and records both sides of it.
  module VoiceNotes
    module_function

    KIND = "voice_notes".freeze
    SOURCE = "voice_notes".freeze
    STYLES = [:notes, :meeting, :interview, :chat].freeze

    # A call taken as chat: what's said goes to Buddy as messages, and the
    # recording is kept for its transcript alone, with nothing summarized.
    CHAT_TRANSCRIPT = "The whole call, both sides, is under Raw notes.".freeze

    # Haiku on the Mini writes it (Buddy::GPT::Fallback.reader); this is what
    # OpenAI uses when the Mini can't be reached.
    FALLBACK_MODEL = "gpt-5.4-mini".freeze

    # Transcript per pass. About twenty minutes of steady talk, and small
    # enough that a pass's attention stays on every line of it.
    BATCH_CHARS = 16_000

    def notes?(message)
      message&.metadata.is_a?(Hash) && message.metadata["kind"] == KIND
    end

    def style_of(message)
      style = message.metadata.to_h["style"].to_s.to_sym
      STYLES.include?(style) ? style : :notes
    end

    # Keeps one pause, as heard. Starts the notes on the first, in
    # `conversation`, as `style`. `line` is the rest of it: `runs` saying who
    # said which part when that's known, `id`, the page's own for the line, and
    # `at`, when it was said, which for a retry is a while ago.
    #
    # The page saves a line while it's still being said too (`partial`), so
    # nothing heard lives only on the phone for long. The same `id` again
    # replaces that line's words; the same words again are a retry, kept once.
    def add!(user:, conversation:, session:, text:, style: nil, partial: false, **line)
      words = text.to_s.squish
      return nil if words.blank? || session.blank?

      message = latest_for(user, session) || start!(user, conversation, session, style)
      said = {
        "id"   => line[:id].presence&.to_s,
        "at"   => Lines.said_at(line[:at]).iso8601,
        "text" => words,
        "runs" => Lines.runs(line[:runs]),
      }.compact
      change = message.with_lock {
        heard, result = Lines.keep(heard_of(message), said)
        write!(message, heard) if result
        result
      }
      return message if change.nil?

      broadcast(message)
      tip = change == :added || !partial
      if tip && style_of(message) == :interview && message.metadata["ended_at"].blank?
        BuddyInterviewTipWorker.perform_async(message.id, lines_of(message).length)
      end
      message
    end

    # Takes back the last thing said, for "scratch that". The text it removed,
    # or nil when there was nothing.
    def undo!(user:, session:)
      message = open_for(user, session)
      return nil if message.nil?

      removed = nil
      message.with_lock {
        heard = heard_of(message)
        index = heard.rindex { |line| !line["removed_at"] }
        next if index.nil?

        removed = heard[index]
        heard[index] = removed.merge("removed_at" => Time.current.iso8601)
        write!(message, heard)
      }
      broadcast(message) if removed
      removed&.dig("text")
    end

    # Ends the notes and queues the summary. Notes with nothing left in them
    # just end, hidden.
    #
    # Whatever the phone recorded goes to the Mini to be read in full, even when
    # no line was ever saved: that's the recording the live transcript lost.
    def finish!(user:, session:)
      RecordingTranscript.request_for_session!(user: user, session: session)
      message = open_for(user, session)
      return nil if message.nil?

      message.with_lock {
        message.update!(metadata: message.metadata.merge("ended_at" => Time.current.iso8601))
      }
      BuddyVoiceNotesWorker.perform_async(message.id) if lines_of(message).any?
      message
    end

    def summarize!(message)
      return nil unless notes?(message)
      return nil if message.metadata["summarized_at"].present?
      return nil if style_of(message) == :chat

      lines = lines_of(message)
      return nil if lines.empty?

      draft = write_summary(message, lines, "draft")
      message.with_lock {
        # The recording's summary got there first, and it's the better one.
        next nil if message.metadata["recording_summary"].present?

        reply!(message, draft)
      }
    end

    # The summary again, from the Mini's transcript of the recording rather
    # than the live lines (VoiceNotes::Recording). It takes the first one's
    # place when there is one, and is the first when there isn't.
    def summarize_recording!(message, version)
      transcript = Recording.transcript_for(message)
      return nil unless transcript&.done? && transcript.version == version.to_i
      return nil if message.metadata["recording_summary"].to_i >= transcript.version

      lines = Recording.lines(transcript)
      return nil if lines.empty?

      draft = write_summary(message, lines, "recording_draft", version: transcript.version)
      message.with_lock {
        reply = summary_reply(message)
        if reply
          reply.update!(
            body:     draft,
            metadata: reply.metadata.merge("from_recording" => true, "notes_seconds" => seconds_of(message)).compact,
          )
          broadcast(reply)
        else
          reply!(message, draft, from_recording: true)
        end
        metadata = message.metadata.except("recording_draft", "recording_draft_lines")
        message.update!(metadata: metadata.merge("recording_summary" => transcript.version))
      }
    end

    # The summary of `lines`, a batch at a time. Each pass's draft is kept on
    # the notes under `key`, so a retry carries on from the last one; `version`
    # keeps a draft of an older recording from being carried into a newer one.
    def write_summary(message, lines, key, version: nil)
      saved = message.metadata["#{key}_version"].to_i == version.to_i
      done  = saved ? message.metadata["#{key}_lines"].to_i.clamp(0, lines.length) : 0
      draft = message.metadata[key].presence if done.positive?
      batches(lines.drop(done)).each { |batch|
        draft = pass!(message, draft, batch)
        done += batch.length
        message.update!(metadata: message.metadata.merge(
          key                => draft,
          "#{key}_lines"     => done,
          "#{key}_version"   => version,
        ).compact)
      }
      draft
    end

    # The reply a summary of these notes was posted as.
    def summary_reply(message)
      replies = ByteMessage.where(
        user_id:              message.user_id,
        byte_conversation_id: message.byte_conversation_id,
      )
      replies.where("byte_messages.metadata ->> 'notes_id' = ?", message.id.to_s).order(:id).last
    end

    # A call taken as chat, once its recording is read: one message pointing at
    # the transcript, and only the first time.
    def transcript_ready!(message)
      message.with_lock {
        next nil if summary_reply(message)

        reply!(message, CHAT_TRANSCRIPT, from_recording: true)
      }
    end

    # When the summary can't be written, the notes are still all there.
    def give_up!(message)
      return if message.metadata["summarized_at"].present?
      return if message.metadata["recording_summary"].present?

      reply!(message, "I couldn't summarize these notes, but everything you said is under Raw notes.")
    end

    # Lines in order, cut wherever the next would take a batch past
    # BATCH_CHARS. A single line longer than that is a batch of its own.
    def batches(lines)
      size = 0
      lines.slice_before { |line|
        length = line["text"].length + 12
        size += length
        next false unless size > BATCH_CHARS

        size = length
        true
      }.to_a
    end

    # One batch worked into the summary so far. The whole summary comes back.
    def pass!(message, draft, batch)
      client = Buddy::GPT::Fallback.reader(FALLBACK_MODEL)
      result = client.stream(
        instructions: Prompts.summary(
          message.byte_conversation,
          running: draft.present?,
          style:   style_of(message),
          mine:    mine?(batch),
        ),
        input:        [{ role: :user, content: pass_input(message, draft, batch) }],
      )
      record_usage(result, message)
      raise "voice notes summary failed: #{result[:error]}" unless result[:ok]

      text = result[:text].to_s.strip
      raise "voice notes summary was empty" if text.empty?

      text
    ensure
      client.finish if client.respond_to?(:finish)
    end

    # Whether any of these lines is the person's own side of a recorded call.
    def mine?(lines)
      lines.any? { |line|
        Array(line["runs"]).any? { |run| run["speaker"] == RecordingTranscript::MINE }
      }
    end

    # An interview's passes also get what it was for.
    def pass_input(message, draft, batch)
      context = Buddy::InterviewTips.context(message) if style_of(message) == :interview
      input = pass_transcript(message, draft, batch)
      context ? "#{context}\n\n#{input}" : input
    end

    def pass_transcript(message, draft, batch)
      return "My notes:\n\n#{Lines.timed(message, batch)}" if draft.blank?

      <<~TXT
        The summary of my notes so far:

        #{draft}

        The next part of my notes:

        #{Lines.timed(message, batch)}
      TXT
    end

    # What the notes become in Buddy's history: the summary right after them
    # is what Buddy said about them, and replaying hours of transcript on
    # every later turn would cost more than the rest of the thread together.
    def standin(message)
      lines = lines_of(message)
      return nil if lines.empty?

      first, last = [lines.first, lines.last].map { |line| clock(message.user, line["at"]) }
      count = "#{lines.length} #{"line".pluralize(lines.length)}"
      going, done = Prompts::DOING.fetch(style_of(message))
      return "[#{going} since #{first}, #{count} so far]" if message.metadata["ended_at"].blank?

      "[#{done}, #{[first, last].uniq.join("–")}, #{count}; your next message summarizes them]"
    end

    # The open notes of the session `message` was said in, if any.
    def live_for(message)
      session = Buddy::ListeningMode.session_of(message)
      return nil if session.nil? || notes?(message)

      notes = open_for(message.user, session)
      notes if notes && lines_of(notes).any?
    end

    def so_far(message)
      "#{Prompts::SO_FAR}\n#{Lines.timed(message, lines_of(message))}"
    end

    def open_for(user, session)
      return nil if user.nil? || session.blank?

      scope = ByteMessage.where(user: user).where("byte_messages.metadata ->> 'kind' = ?", KIND)
      scope = scope.where("byte_messages.metadata ->> 'voice' = ?", session.to_s)
      scope.where("byte_messages.metadata ->> 'ended_at' IS NULL").order(:id).last
    end

    # The notes of a session, ended or not: a line saved late still belongs
    # with the rest of what was said.
    def latest_for(user, session)
      return nil if user.nil? || session.blank?

      scope = ByteMessage.where(user: user).where("byte_messages.metadata ->> 'kind' = ?", KIND)
      scope.where("byte_messages.metadata ->> 'voice' = ?", session.to_s).order(:id).last
    end

    # A session that ended without saying so (a reload, a dead phone) leaves
    # its notes open. Starting new ones in the thread finishes those.
    def start!(user, conversation, session, style)
      stale = ByteMessage.where(user: user, byte_conversation: conversation)
      stale = stale.where("byte_messages.metadata ->> 'kind' = ?", KIND)
      stale = stale.where("byte_messages.metadata ->> 'ended_at' IS NULL")
      stale.find_each { |old| finish!(user: user, session: old.metadata["voice"]) }

      style = style.to_s.to_sym
      conversation.byte_messages.create!(
        user:         user,
        direction:    :outbound,
        state:        :delivered,
        body:         "",
        delivered_at: Time.current,
        metadata:     {
          "kind"   => KIND,
          "voice"  => session.to_s,
          "style"  => STYLES.include?(style) ? style : :notes,
          "lines"  => [],
          "hidden" => true,
        },
      )
    end

    # Every line heard, taken back or not.
    def heard_of(message)
      Array(message.metadata.to_h["lines"]).select { |line| line.is_a?(Hash) && line["text"].present? }
    end

    # The notes: what was heard, less what was taken back.
    def lines_of(message)
      heard_of(message).reject { |line| line["removed_at"] }
    end

    # Hidden while there's nothing to show, so the thread never has a blank
    # bubble, and once summarized, when the summary stands in for it.
    def write!(message, heard)
      kept = heard.reject { |line| line["removed_at"] }
      metadata = message.metadata.to_h.merge("lines" => heard)
      hide = kept.empty? || metadata["summarized_at"].present?
      metadata = hide ? metadata.merge("hidden" => true) : metadata.except("hidden")
      message.update!(body: Lines.body(kept), metadata: metadata)
    end

    def reply!(message, text, from_recording: false)
      reply = Buddy::CompanionDelivery.deliver_plain(
        user:         message.user,
        conversation: message.byte_conversation,
        text:         text,
        metadata:     {
          "kind"           => "buddy",
          "source"         => SOURCE,
          "in_reply_to"    => message.id,
          "notes_id"       => message.id,
          "from_recording" => (true if from_recording),
          "notes_seconds"  => seconds_of(message),
        }.compact,
      )
      done = message.metadata.except("draft", "draft_lines", "draft_version", "tipping_at")
      message.update!(metadata: done.merge("summarized_at" => Time.current.iso8601, "hidden" => true))
      broadcast(message)
      reply
    end

    # How long the notes ran, for the Raw notes button: the recording's own
    # length once the Mini has read it, else from the first line said to when
    # they ended. Nil when there's nothing to go on.
    def seconds_of(message)
      transcript = Recording.transcript_for(message)
      length = transcript&.done? ? transcript.result.to_h["duration"].to_f : 0
      return length.round if length.positive?

      lines = lines_of(message)
      return nil if lines.empty?

      from = Time.zone.parse(lines.first["at"].to_s)
      to = Time.zone.parse((message.metadata["ended_at"].presence || lines.last["at"]).to_s)
      from && to && to > from ? (to - from).round : nil
    end

    def clock(user, at)
      user.timezone { Time.zone.parse(at.to_s)&.strftime("%-l:%M %p") }.to_s
    end

    def record_usage(result, message)
      BuddyUsage.record!(
        result,
        user:         message.user,
        kind:         :voice_notes,
        conversation: message.byte_conversation,
        message:      message,
      )
    rescue StandardError => e
      Rails.logger.warn("[Buddy::VoiceNotes] usage record failed: #{e.class}: #{e.message}")
    end

    def broadcast(message)
      MonitorChannel.broadcast_to(message.user, {
        id:      :byte,
        channel: :byte,
        data:    { kind: :message, message: message.as_wire },
      })
    end
  end
end
