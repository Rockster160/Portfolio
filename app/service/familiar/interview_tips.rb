module Familiar
  # Tips from Familiar during an interview recorded out loud (Familiar::VoiceNotes
  # with the `interview` style). Each line said queues a look at the latest of
  # it, and Familiar posts a tip in the thread when the moment calls for one: the
  # points to make in an answer, a detail worth holding on to. Most looks find
  # nothing to say, and say nothing.
  #
  # A tip goes in the thread without a push: the phone is on the table, in the
  # middle of an interview.
  module InterviewTips
    module_function

    SOURCE = "interview_tip".freeze

    # Transcript a tip is written from: the last few minutes, which is where
    # the question being answered is.
    RECENT_CHARS = 6_000

    # Tips already given, so the next one doesn't say the same thing again.
    KEPT = 8

    # A tip pass that started this long ago without finishing has died, and
    # the next line can start another.
    STALE = 2.minutes

    # How much of the interview's brief comes along: its opening sections are
    # what the conversation is about and what to have in mind.
    PREP_CHARS = 8_000

    # A tip for the interview going on, written from its last few minutes, or
    # nothing when the latest lines don't call for one. `through` is how many
    # lines there were when this was queued: a newer line has its own job, so
    # this one stands down, and a pass already running picks up what came in
    # while it worked before it lets go.
    def tip!(message, through)
      return nil unless VoiceNotes.notes?(message) && VoiceNotes.style_of(message) == :interview
      return nil if message.metadata["ended_at"].present?
      return nil if VoiceNotes.lines_of(message).length != through || !claim!(message)

      begin
        tips = []
        loop do
          seen = VoiceNotes.lines_of(message.reload).length
          tips << pass!(message)
          message.with_lock {
            message.update!(metadata: message.metadata.merge("tip_through" => seen))
          }
          break if message.reload.metadata["ended_at"].present?
          break if VoiceNotes.lines_of(message).length == seen
        end
        tips.compact
      ensure
        message.with_lock { message.update!(metadata: message.metadata.except("tipping_at")) }
      end
    end

    def instructions(conversation)
      name = conversation&.familiar_name.presence || "Familiar"
      <<~TXT
        You are #{name}, listening in on a job interview through the phone of the person you help, who is the one being interviewed. What you have is a live speech-to-text transcript, one line per pause, each with the time it was said. Lines are labeled with who said them, told apart by voice alone ("Speaker 1", "Speaker 2"); the labels carry no names, so work out from what's said which speaker is them. A line with no label couldn't be placed.

        You get the latest of it every so often. Give them a tip only when the last few lines call for one:
        - They've just been asked something: the points worth making in the answer, drawn from what you know about them and the role, and any part of the question that's easy to miss.
        - Something came up worth holding on to: a name, a number, a detail about the team or the process, something they said they'd follow up on.
        - Their answer is drifting from what was asked, or missed part of it.

        They're glancing at it mid-interview, so a tip is one to three short bullets of a few words each, never sentences of advice. Never repeat a tip you already gave. When the last lines don't call for anything new, reply with exactly NONE.
      TXT
    end

    # Only one tip pass at a time. A claim left by a pass that died gives way.
    def claim!(message)
      message.with_lock {
        started = message.metadata["tipping_at"].presence&.then { |at| Time.zone.parse(at) }
        next false if started && started > STALE.ago

        message.update!(metadata: message.metadata.merge("tipping_at" => Time.current.iso8601))
        true
      }
    end

    # One look at the latest of the interview. The tip it posted, or nil.
    def pass!(message)
      recent = VoiceNotes::Lines.timed(message, VoiceNotes.lines_of(message)).last(RECENT_CHARS)
      given = Array(message.metadata["tips"]).last(KEPT)
      input = [
        context(message),
        ("Tips you already gave:\n\n#{given.join("\n\n")}" if given.any?),
        "The interview so far#{" (the latest of it)" if recent.length == RECENT_CHARS}:\n\n#{recent}",
      ].compact.join("\n\n")

      client = Familiar::Oracle::Fallback.reader(VoiceNotes::FALLBACK_MODEL)
      result = client.stream(
        instructions: instructions(message.conversation),
        input:        [{ role: :user, content: input }],
      )
      VoiceNotes.record_usage(result, message)
      tip = result[:text].to_s.strip
      return nil if !result[:ok] || tip.empty? || tip.match?(/\ANONE\W*\z/i)

      message.with_lock {
        kept = (Array(message.metadata["tips"]) + [tip]).last(KEPT)
        message.update!(metadata: message.metadata.merge("tips" => kept))
      }
      Familiar::CompanionDelivery.deliver_plain(
        user:         message.user,
        conversation: message.conversation,
        text:         tip,
        push:         false,
        metadata:     { "kind" => "familiar", "source" => SOURCE, "in_reply_to" => message.id },
      )
    ensure
      client.finish if client.respond_to?(:finish)
    end

    # The interview on their tracker that these most likely are: one booked for
    # around when they started. What it's for, how it's gone so far, and the
    # brief written for it.
    def context(message)
      prep, job = interview_for(message)
      return nil if job.nil?

      known = [
        "Company: #{job.company}",
        ("Role: #{job.role}" if job.role.present?),
        ("Location: #{job.location}" if job.location.present?),
        ("Pay: #{job.pay}" if job.pay.present?),
      ].compact
      history = job.beats.sort_by(&:occurred_at).last(6).map { |note|
        "- #{note.occurred_at.to_date}, #{note.tag_label}: #{note.headline.to_s.truncate(240)}"
      }
      parts = ["The interview on their tracker booked for around now:\n#{known.join("\n")}"]
      parts << "What's happened with it so far:\n#{history.join("\n")}" if history.any?
      parts << "The brief they read before it:\n\n#{prep.body.truncate(PREP_CHARS)}" if prep
      parts.join("\n\n")
    end

    # A brief written for an interview at around the time these started, or
    # else a booking on the tracker for then. [brief or nil, job application]
    def interview_for(message)
      started = message.created_at
      around = (started - 2.hours)..(started + 1.hour)
      jobs = JobApplication.live.where(user_id: message.user_id)
      prep = InterviewPrep.where(job_application: jobs, interview_at: around)
      prep = prep.min_by { |row| (row.interview_at - started).abs }
      return [prep, prep.job_application] if prep

      booked = JobNote.where(job_application: jobs, tag: :scheduled, follow_up_at: around)
      [nil, booked.min_by { |note| (note.follow_up_at - started).abs }&.job_application]
    end
  end
end
