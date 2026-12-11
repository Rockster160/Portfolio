# Hands a recording to the Mini to be transcribed (RecordingTranscript).
#
# A few tries over several minutes covers a Mini that's restarting. Past that
# the job just waits: the Mini asks for everything still waiting each time
# the Mac agent starts, so a Mini that was off picks it up when it's back.
class RecordingTranscriptRelayWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 5

  def perform(id, version)
    transcript = RecordingTranscript.find_by(id: id)
    return if transcript.nil? || !transcript.waiting? || transcript.version != version

    MacAgent.transcribe(transcript.relay_payload)
    transcript.update!(relayed_at: Time.current)
  end
end
