module Transcripts
  # An interview taken out loud in the app (Familiar::VoiceNotes in the interview
  # style), once the Mini has read its recording: made into the same transcript
  # an interview's recording becomes, so it has a page and is read for how it
  # went.
  #
  # It's filed on the interview the clock says it was (Filing). One the clock
  # can't place still gets read and announced, with feedback that doesn't lean
  # on a job, and waits on its own page to be filed by hand.
  #
  # Recorded on the Mac, the person's own side is known (speaker 0), so who is
  # who is already settled. From the phone every voice is `Speaker N`, and the
  # speakers pass works out which one is them.
  module FromInterview
    module_function

    TITLE = "Recorded interview".freeze

    def call(recording)
      return nil unless recording.notes? && recording.style.to_s == "interview"
      return recording.job_transcript if recording.job_transcript
      return nil if recording.segments.empty?

      transcript = JobTranscript.create!(
        user:        recording.user,
        title:       TITLE,
        occurred_at: recording.started_at,
        speakers:    speakers(recording),
        turns:       FromRecording.turns(recording),
      )
      recording.update!(job_transcript: transcript)
      Filing.call(transcript)
      FromRecording.start_reading(transcript)
      transcript
    end

    # Everyone on a call recorded on the Mac, with the person's own side marked
    # and named. Empty otherwise, which is what sends it through the speakers
    # pass.
    def speakers(recording)
      return {} unless recording.sided?

      numbers = recording.segments.pluck(:speaker).uniq
      numbers.to_h { |number|
        label = RecordingTranscript.label(number)
        mine = number == RecordingTranscript::MINE
        [label, { "name" => mine ? recording.user.first_name.to_s : "", "me" => mine }]
      }
    end
  end
end
