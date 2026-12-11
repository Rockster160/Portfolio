# Summarizes notes taken out loud once their session ends (Familiar::VoiceNotes),
# and again from the Mini's transcript of the recording when that lands
# (`recording_version`, Familiar::VoiceNotes::Recording).
#
# Retried because the summary is the whole point of having taken them; when
# every try fails, the reply says so, and the notes are still in the thread.
class FamiliarVoiceNotesWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 3

  sidekiq_retries_exhausted { |job, _error|
    message = Message.find_by(id: job["args"].first)
    Familiar::VoiceNotes.give_up!(message) if message
  }

  def perform(message_id, recording_version=nil)
    message = Message.find_by(id: message_id)
    return if message.nil?

    if recording_version
      Familiar::VoiceNotes.summarize_recording!(message, recording_version)
    else
      Familiar::VoiceNotes.summarize!(message)
    end
  end
end
