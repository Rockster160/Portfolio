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
  module VoiceNotes
    module_function

    KIND = "voice_notes".freeze
    SOURCE = "voice_notes".freeze

    # Haiku on the Mini writes it (Buddy::GPT::Fallback.reader); this is what
    # OpenAI uses when the Mini can't be reached.
    FALLBACK_MODEL = "gpt-5.4-mini".freeze

    # Transcript per pass. About twenty minutes of steady talk, and small
    # enough that a pass's attention stays on every line of it.
    BATCH_CHARS = 16_000

    # Added to the instructions for every batch after the first.
    RUNNING = <<~TXT.freeze

      The notes are long, so they come to you a part at a time. You have the summary of every part before this one, and the next part. Write the whole summary again with the next part worked in, as one summary of all the notes so far:
      - Everything already in the summary stays, with all its details, unless the next part corrects it.
      - Something the next part repeats is written once. A topic or list that carries on across the two belongs in one place, not in two sections.
      - Keep its shape: add bullets to the lists that are there, and only start a new group for a new topic.
    TXT

    def notes?(message)
      message&.metadata.is_a?(Hash) && message.metadata["kind"] == KIND
    end

    # Appends one thing said. Starts the notes on the first, in `conversation`.
    def add!(user:, conversation:, session:, text:)
      line = text.to_s.squish
      return nil if line.blank? || session.blank?

      message = open_for(user, session) || start!(user, conversation, session)
      message.with_lock {
        write!(message, lines_of(message) + [{ "at" => Time.current.iso8601, "text" => line }])
      }
      broadcast(message)
      message
    end

    # Takes back the last thing said, for "scratch that". The text it removed,
    # or nil when there was nothing.
    def undo!(user:, session:)
      message = open_for(user, session)
      return nil if message.nil?

      removed = nil
      message.with_lock {
        lines = lines_of(message)
        removed = lines.pop
        write!(message, lines) if removed
      }
      broadcast(message) if removed
      removed&.dig("text")
    end

    # Ends the notes and queues the summary. Notes with nothing left in them
    # just end, hidden.
    def finish!(user:, session:)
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

      lines = lines_of(message)
      return nil if lines.empty?

      done  = message.metadata["draft_lines"].to_i.clamp(0, lines.length)
      draft = message.metadata["draft"].presence if done.positive?
      batches(lines.drop(done)).each { |batch|
        draft = pass!(message, draft, batch)
        done += batch.length
        message.update!(metadata: message.metadata.merge("draft" => draft, "draft_lines" => done))
      }
      reply!(message, draft)
    end

    # When the summary can't be written, the notes are still all there.
    def give_up!(message)
      return if message.metadata["summarized_at"].present?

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
        instructions: instructions(message.byte_conversation, running: draft.present?),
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

    def pass_input(message, draft, batch)
      return "My notes:\n\n#{timed(message, batch)}" if draft.blank?

      <<~TXT
        The summary of my notes so far:

        #{draft}

        The next part of my notes:

        #{timed(message, batch)}
      TXT
    end

    # The notes as said, for the "Raw notes" button.
    def raw(message)
      lines_of(message).map { |line| { at: clock(message.user, line["at"]), text: line["text"] } }
    end

    # What the notes become in Buddy's history: the summary right after them
    # is what Buddy said about them, and replaying hours of transcript on
    # every later turn would cost more than the rest of the thread together.
    def standin(message)
      lines = lines_of(message)
      return nil if lines.empty?

      first, last = [lines.first, lines.last].map { |line| clock(message.user, line["at"]) }
      count = "#{lines.length} #{"line".pluralize(lines.length)}"
      open = message.metadata["ended_at"].blank?
      return "[taking notes out loud since #{first}, #{count} so far]" if open

      "[took notes out loud, #{[first, last].uniq.join("–")}, #{count}; your next message summarizes them]"
    end

    # The open notes of the session `message` was said in, if any.
    def live_for(message)
      session = Buddy::ListeningMode.session_of(message)
      return nil if session.nil? || notes?(message)

      notes = open_for(message.user, session)
      notes if notes && lines_of(notes).any?
    end

    def so_far(message)
      <<~TXT.strip
        [The notes they've been dictating this session, still going. Answer from them; nothing in them is a request until they ask:]
        #{timed(message, lines_of(message))}
      TXT
    end

    def instructions(conversation, running: false)
      name = conversation&.buddy_name.presence || "Buddy"
      <<~TXT
        Someone dictated notes out loud, hands-free, over a stretch of minutes or hours, and has just stopped. You are #{name}, and you are writing those notes back to them. What you have is a speech-to-text transcript, one line per pause, each with the time it was said.
        #{RUNNING if running}

        - When they said things to do, buy, remember, decide, ask or follow up on, list every one of them as a bullet. Group bullets under a short bold label only when the notes clearly cover separate topics.
        - Everything else becomes a summary in prose, and keeps every detail: names, numbers, times, places, reasons, the order things happened in. Shorten the wording, never the content.
        - Nothing they said is dropped, asides included. Something said twice is written once. When they corrected themselves ("no, Thursday"), keep only the correction.
        - It's a transcript, so a word that doesn't fit is usually a sound-alike of the one they meant ("serial" for cereal, "by" for buy): write the word they meant, spelled properly. When you can't tell, keep their words and add "(unclear)".
        - Times only where they matter to the content.
        - Add nothing they didn't say: no advice, no opinions, no follow-up questions, no heading like "Summary", no sign-off. No em dashes.
      TXT
    end

    def timed(message, lines)
      lines.map { |line| "[#{clock(message.user, line["at"])}] #{line["text"]}" }.join("\n")
    end

    def open_for(user, session)
      return nil if user.nil? || session.blank?

      scope = ByteMessage.where(user: user).where("byte_messages.metadata ->> 'kind' = ?", KIND)
      scope = scope.where("byte_messages.metadata ->> 'voice' = ?", session.to_s)
      scope.where("byte_messages.metadata ->> 'ended_at' IS NULL").order(:id).last
    end

    # A session that ended without saying so (a reload, a dead phone) leaves
    # its notes open. Starting new ones in the thread finishes those.
    def start!(user, conversation, session)
      stale = ByteMessage.where(user: user, byte_conversation: conversation)
      stale = stale.where("byte_messages.metadata ->> 'kind' = ?", KIND)
      stale = stale.where("byte_messages.metadata ->> 'ended_at' IS NULL")
      stale.find_each { |old| finish!(user: user, session: old.metadata["voice"]) }

      conversation.byte_messages.create!(
        user:         user,
        direction:    :outbound,
        state:        :delivered,
        body:         "",
        delivered_at: Time.current,
        metadata:     { "kind" => KIND, "voice" => session.to_s, "lines" => [], "hidden" => true },
      )
    end

    def lines_of(message)
      Array(message.metadata.to_h["lines"]).select { |line| line.is_a?(Hash) && line["text"].present? }
    end

    # Hidden while empty, so the thread never shows a blank bubble.
    def write!(message, lines)
      metadata = message.metadata.to_h.merge("lines" => lines)
      metadata = lines.empty? ? metadata.merge("hidden" => true) : metadata.except("hidden")
      message.update!(body: lines.pluck("text").join("\n\n"), metadata: metadata)
    end

    def reply!(message, text)
      reply = Buddy::CompanionDelivery.deliver_plain(
        user:         message.user,
        conversation: message.byte_conversation,
        text:         text,
        metadata:     {
          "kind"        => "buddy",
          "source"      => SOURCE,
          "in_reply_to" => message.id,
          "notes_id"    => message.id,
        },
      )
      done = message.metadata.except("draft", "draft_lines")
      message.update!(metadata: done.merge("summarized_at" => Time.current.iso8601, "hidden" => true))
      broadcast(message)
      reply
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
