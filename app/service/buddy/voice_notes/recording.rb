module Buddy
  module VoiceNotes
    # The Mini's transcript of what the phone recorded while notes were taken
    # (RecordingTranscript), set beside the live lines.
    #
    # The live lines are what the phone's recognizer made of each pause as it
    # went, and they can lose things: a stretch it never heard, a line the page
    # never saved. The recording is the whole of it, read in one go with who
    # said what worked out across the full conversation. So it's the backstop:
    #
    # - Raw notes shows it, with speakers and times, under the live lines.
    # - The summary is written again from it whenever the live lines are
    #   missing a real share of it, and always for a meeting or an interview,
    #   where who said what is the point. The new summary replaces the first
    #   one in place.
    # - Notes that never saved a single line still get one: a notes message is
    #   made for them, and the summary is written from the recording alone.
    # - A call taken as chat has no notes of its own, only the recording: it
    #   gets a notes message too, and a line saying the transcript is there.
    module Recording
      module_function

      # Live lines holding less than this share of the recording's words have
      # lost stretches of it.
      COVERED = 0.8

      # Takes in a finished transcript and, when it should, queues the summary
      # written from it.
      def apply!(transcript)
        message = notes_for(transcript)
        return nil if message.nil?

        message.with_lock {
          metadata = message.metadata.to_h.merge("recording_id" => transcript.id)
          metadata["ended_at"] ||= Time.current.iso8601
          message.update!(metadata: metadata)
        }
        VoiceNotes.broadcast(message)
        if VoiceNotes.style_of(message) == :chat
          VoiceNotes.transcript_ready!(message) if transcript.segments.any?
        elsif rewrite?(message, transcript)
          BuddyVoiceNotesWorker.perform_async(message.id, transcript.version)
        end
        message
      end

      def rewrite?(message, transcript)
        return false if transcript.segments.empty?
        return true if [:meeting, :interview].include?(VoiceNotes.style_of(message))

        live = VoiceNotes.lines_of(message).sum { |line| line["text"].to_s.split.length }
        live < transcript.words * COVERED
      end

      def transcript_for(message)
        id = message.metadata.to_h["recording_id"]
        id.present? ? RecordingTranscript.find_by(id: id, user_id: message.user_id) : nil
      end

      # The recording as notes lines, one per turn, so the summary reads it
      # exactly as it reads the live ones.
      def lines(transcript)
        transcript.segments.each_with_index.map { |segment, index|
          {
            "id"   => "recording-#{index}",
            "at"   => transcript.said_at(segment).iso8601,
            "text" => segment[:text],
            "runs" => [{ "speaker" => segment[:speaker], "text" => segment[:text] }],
          }
        }
      end

      # For Raw notes: where the transcript of the recording has got to, and
      # once it's in, every turn.
      def raw(message)
        transcript = transcript_for(message) ||
          RecordingTranscript.find_by(user_id: message.user_id, session: message.metadata.to_h["voice"])
        return nil if transcript.nil?

        turns = transcript.done? ? transcript.segments : []
        {
          status: transcript.status,
          lines:  turns.map { |segment|
            said = transcript.said_at(segment)
            {
              at:      VoiceNotes.clock(message.user, said.iso8601),
              said_at: said.iso8601(3),
              speaker: RecordingTranscript.label(segment[:speaker]),
              text:    segment[:text],
            }
          },
        }
      end

      # The notes this recording belongs to. A session that never saved a line
      # has none yet, so it gets them now, already ended. Made directly rather
      # than through `start!`, which would end whatever notes are open in that
      # thread right now, and those could be a new session that's still going.
      def notes_for(transcript)
        found = VoiceNotes.latest_for(transcript.user, transcript.session)
        return found if found

        conversation = transcript.byte_conversation || ByteConversation.primary_for(transcript.user)
        return nil if conversation.nil?

        style = transcript.style.to_s.to_sym
        conversation.byte_messages.create!(
          user:         transcript.user,
          direction:    :outbound,
          state:        :delivered,
          body:         "",
          delivered_at: Time.current,
          metadata:     {
            "kind"         => KIND,
            "voice"        => transcript.session,
            "style"        => STYLES.include?(style) ? style : :notes,
            "lines"        => [],
            "hidden"       => true,
            "ended_at"     => Time.current.iso8601,
            "recording_id" => transcript.id,
          },
        )
      end
    end
  end
end
