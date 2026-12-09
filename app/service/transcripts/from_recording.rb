module Transcripts
  # A recording dropped on an interview, back from the Mini as turns with
  # speakers and times (RecordingTranscript), made into the same transcript a
  # dropped file becomes.
  #
  # The Mini numbers voices in the order they first talk and names nobody, so
  # every turn is on `Speaker N`. Which of them is him is the speakers pass's
  # to settle, exactly as for a recorder's export that labelled people the same
  # way. The audio is kept on the transcript as the file it was read from.
  module FromRecording
    module_function

    def call(recording)
      return recording.job_transcript if recording.job_transcript
      return nil if recording.segments.empty? || recording.job_application.nil?

      transcript = recording.job_application.transcripts.new(
        user:        recording.user,
        job_note:    recording.job_note,
        title:       recording.title.presence || File.basename(recording.file.filename.to_s, ".*"),
        occurred_at: recording.started_at,
        turns:       turns(recording),
      )
      transcript.file.attach(recording.file.blob) if recording.file.attached?
      transcript.save!
      recording.update!(job_transcript: transcript)
      # The audio moves to the transcript, so it's never on two records that
      # could each purge it from under the other.
      recording.file.detach
      start_reading(transcript)
      transcript
    end

    def turns(recording)
      recording.segments.map { |segment|
        label = RecordingTranscript.label(segment[:speaker])
        {
          "raw"     => label,
          "speaker" => label,
          "at"      => segment[:start],
          "to"      => segment[:end],
          "text"    => segment[:text],
        }
      }
    end

    # A queue that isn't there doesn't undo a transcript that landed.
    def start_reading(transcript)
      TranscriptSpeakersWorker.perform_async(transcript.id)
    rescue StandardError => e
      Rails.logger.warn("recording speakers enqueue failed: #{e.class}: #{e.message}")
    end
  end
end
