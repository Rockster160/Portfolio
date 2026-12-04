# A piece of the audio recorded while notes were taken out loud
# (VoiceRecorder.swift). The phone sends each piece once it's closed and keeps
# it until this answers, so the same piece can come twice and is kept once.
#
# A piece recorded while nothing was being transcribed live (the app in the
# background, the recognizer down) comes with `text`, what the phone made of
# it afterwards, and that goes into the notes as a line of its own.
class Api::Ios::VoiceAudioController < Api::Ios::BaseController
  def create
    session = params.require(:session).to_s
    piece = params.require(:piece).to_s
    audio = VoiceNoteAudio.find_or_initialize_by(session: session, piece: piece)
    raise ::ActiveRecord::RecordNotFound if audio.persisted? && audio.user_id != current_user.id

    if audio.new_record?
      file = params.require(:file)
      audio.assign_attributes(
        user:       current_user,
        started_at: Time.zone.parse(params.require(:started_at).to_s),
        duration:   params[:duration].to_f,
      )
      audio.file.attach(file)
      audio.save!
    end
    recover(audio) if params[:text].present?

    render json: { ok: true }, status: :created
  end

  private

  def recover(audio)
    convo = current_user.byte_conversations.active.buddy.find_by(id: params[:conversation_id])
    convo ||= ByteConversation.primary_for(current_user)
    return if convo.nil?

    Buddy::VoiceNotes.add!(
      user:         current_user,
      conversation: convo,
      session:      audio.session,
      text:         params[:text],
      style:        params[:style],
      id:           "audio-#{audio.piece}",
      at:           audio.started_at.iso8601,
    )
  end
end
