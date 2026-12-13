# When each event a hot link logs was last logged, for the watch to show the
# real time on its button rather than only its own presses. The watch sends its
# logs as a JSON list of keys, each a name with its notes on the next line, as
# notes can hold commas. A build from before notes counted sends bare names,
# comma-separated, and gets each name's time whatever its notes.
class Api::Ios::LogsController < Api::Ios::BaseController
  def index
    latest = AppDevices::EventLog.latest(current_user, keys.first(50))
    render json: { logged: latest.map { |name, at| { name: name, at: at&.iso8601 } } }
  end

  private

  def keys
    return params[:names].to_s.split(",") if params[:keys].blank?

    Array(JSON.parse(params[:keys].to_s)).map(&:to_s)
  rescue JSON::ParserError
    []
  end
end
