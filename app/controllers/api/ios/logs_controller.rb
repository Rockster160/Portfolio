# When each event a hot link logs was last logged, for the watch to show the
# real time on its button rather than only its own presses. The names come
# comma-separated, as the app's query strings carry no lists.
class Api::Ios::LogsController < Api::Ios::BaseController
  def index
    names = params[:names].to_s.split(",").first(50)
    latest = AppDevices::EventLog.latest(current_user, names)
    render json: { logged: latest.map { |name, at| { name: name, at: at&.iso8601 } } }
  end
end
