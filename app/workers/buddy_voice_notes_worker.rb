# Summarizes notes taken out loud once their session ends (Buddy::VoiceNotes).
#
# Retried because the summary is the whole point of having taken them; when
# every try fails, the reply says so, and the notes are still in the thread.
class BuddyVoiceNotesWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 3

  sidekiq_retries_exhausted { |job, _error|
    message = ByteMessage.find_by(id: job["args"].first)
    Buddy::VoiceNotes.give_up!(message) if message
  }

  def perform(message_id)
    message = ByteMessage.find_by(id: message_id)
    return if message.nil?

    Buddy::VoiceNotes.summarize!(message)
  end
end
