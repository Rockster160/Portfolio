class BuddyInterviewTipWorker
  include Sidekiq::Worker

  # A tip is about the moment it was asked for. A retry would land after the
  # conversation had moved on, and the next line queues a fresh look anyway.
  sidekiq_options queue: :default, retry: false

  def perform(message_id, through)
    message = ByteMessage.find_by(id: message_id)
    return if message.nil?

    Buddy::InterviewTips.tip!(message, through)
  end
end
