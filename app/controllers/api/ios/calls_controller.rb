# A call on the Mac (CallWatcher.swift): another app started using the mic, so
# the familiar asks in the thread how to listen (Familiar::CallAsk), the call ending
# settles a question nobody answered, and listening started by hand on the Mac
# says so on the question.
class Api::Ios::CallsController < Api::Ios::BaseController
  def create
    message = Familiar::CallAsk.ask!(
      device: current_device,
      app:    params[:app].to_s.strip.truncate(60),
      call:   params.require(:call).to_s,
    )
    render json: { message_id: message.id }, status: :created
  end

  # Listening started by hand on the Mac, for a call the familiar had asked about.
  def answered
    Familiar::CallAsk.answered!(device: current_device, call: params.require(:call).to_s, style: params[:style])
    head :no_content
  end

  # Listening stopped before the call did: the question says when it ran.
  def stopped
    Familiar::CallAsk.stopped!(device: current_device, call: params.require(:call).to_s)
    head :no_content
  end

  def ended
    Familiar::CallAsk.ended!(device: current_device, call: params.require(:call).to_s)
    head :no_content
  end
end
