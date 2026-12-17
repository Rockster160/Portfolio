# A call on the Mac (CallWatcher.swift): another app started using the mic, so
# the familiar asks in the thread how to listen (Familiar::CallAsk), the call ending
# settles a question nobody answered, and listening started by hand on the Mac
# says so on the question.
#
# Both ends of the call are also a `call` invocation, so a lookout or a spell
# can hang off "when I'm off the call".
class Api::Ios::CallsController < Api::Ios::BaseController
  def create
    app = params[:app].to_s.strip.truncate(60)
    message = Familiar::CallAsk.ask!(device: current_device, app: app, call: params.require(:call).to_s)
    invoke_scope(:call, { action: :started, app: app, device: current_device.name })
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
    # The Mac sends only the call; which app it was is on the row about to close.
    open = ::Omen.open_for(current_user, Familiar::CallAsk.omen_key(current_device))
    app  = open&.metadata.to_h.dig("call", "app").presence
    Familiar::CallAsk.ended!(device: current_device, call: params.require(:call).to_s)
    invoke_scope(:call, { action: :ended, app: app, device: current_device.name })
    head :no_content
  end
end
