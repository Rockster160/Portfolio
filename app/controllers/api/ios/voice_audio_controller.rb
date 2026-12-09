# A piece of the audio recorded while notes were taken out loud
# (VoiceRecorder.swift). The phone sends each piece once it's closed and keeps
# it until this answers, so the same piece can come twice and is kept once.
#
# A piece recorded while nothing was being transcribed live (the app in the
# background, the recognizer down) comes with `text`, what the phone made of
# it afterwards, and that goes into the notes as a line of its own.
#
# The last piece of a session (`last`) asks the Mini for the transcript of the
# whole recording, and so does any piece that turns up after that was asked:
# it belongs in the transcript too (RecordingTranscript).
#
# A call recorded on the Mac sends two pieces for each stretch, one per `side`
# (VoiceNoteAudio::SIDES).
class Api::Ios::VoiceAudioController < Api::Ios::BaseController
  # Pieces run about a minute. One far shorter that isn't the last is a
  # recorder gone wrong, cutting a piece per buffer, and is refused before it
  # can fill storage: the app drops a piece it's refused rather than sending it
  # again.
  SHORTEST = 1.0

  def create
    session = params.require(:session).to_s
    piece = params.require(:piece).to_s
    if params[:duration].to_f < SHORTEST && params[:last].to_s != "1"
      return render(json: { error: "too short to be a piece" }, status: :unprocessable_entity)
    end

    audio = VoiceNoteAudio.find_or_initialize_by(session: session, piece: piece)
    raise ::ActiveRecord::RecordNotFound if audio.persisted? && audio.user_id != current_user.id

    fresh = audio.new_record?
    if fresh
      file = params.require(:file)
      audio.assign_attributes(
        user:              current_user,
        started_at:        Time.zone.parse(params.require(:started_at).to_s),
        duration:          params[:duration].to_f,
        style:             params[:style].presence,
        side:              side,
        byte_conversation: conversation,
      )
      audio.file.attach(file)
      audio.save!
    end
    recover(audio) if params[:text].present?
    transcribe(audio) if fresh

    render json: { ok: true }, status: :created
  end

  private

  def side
    given = params[:side].to_s
    VoiceNoteAudio::SIDES.map(&:to_s).include?(given) ? given : nil
  end

  def conversation
    @conversation ||= (
      current_user.byte_conversations.active.buddy.find_by(id: params[:conversation_id]) ||
      ByteConversation.primary_for(current_user)
    )
  end

  def recover(audio)
    return if conversation.nil?

    Buddy::VoiceNotes.add!(
      user:         current_user,
      conversation: conversation,
      session:      audio.session,
      text:         params[:text],
      style:        params[:style],
      id:           "audio-#{audio.piece}",
      at:           audio.started_at.iso8601,
    )
  end

  def transcribe(audio)
    last = params[:last].to_s == "1"
    return unless last || RecordingTranscript.requested_for?(current_user, audio.session)

    RecordingTranscript.request_for_session!(user: current_user, session: audio.session)
  end
end
