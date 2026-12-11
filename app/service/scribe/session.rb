require "net/http"

module Scribe
  # The drafting model's session on the Mini: the Mac agent's turn sessions
  # (~/code/Byte/turn_sessions.rb) opened with `keep`, so the transcript is
  # saved under the draft's own uuid and opening it again later picks up where
  # it left off.
  #
  # Its own client rather than the familiar's. A failure here is one draft going
  # wrong, and must never mark the Mini down for everyone's turns the way
  # Familiar::Oracle::ClaudeClient does.
  class Session
    # One round, model time included. The Mac agent gives up on a reply at 120s.
    TIMEOUT_SECONDS = 130

    Failed = Class.new(StandardError)

    attr_reader :id

    def initialize(id, url: nil)
      @id  = id
      @url = url
    end

    # Starts the session, or picks its saved transcript back up: `resumed` in
    # what comes back says which.
    def open!(system:, model:, effort:, tools:)
      post!(action: :open, system: system, model: model, effort: effort, tools: tools, keep: id)
    end

    # A round ends on the model's calls or its reply: `{kind:, text:, calls:}`.
    def say(message)
      post!(action: :say, id: id, message: message)
    end

    def answer(results)
      post!(action: :answer, id: id, results: results)
    end

    # The process goes; the transcript stays for next time.
    def close
      post!(action: :close, id: id)
    rescue Failed
      nil
    end

    # The process and the transcript both go.
    def forget!
      post!(action: :forget, id: id)
    end

    private

    def post!(**payload)
      uri  = URI("#{@url || MacAgent.base_url(:mini)}/familiar/turn")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl      = uri.scheme == "https"
      http.open_timeout = 5
      http.read_timeout = TIMEOUT_SECONDS
      request = Net::HTTP::Post.new(
        uri,
        "Content-Type"       => "application/json",
        "X-Mac-Agent-Secret" => MacAgent.secret,
      )
      request.body = JSON.generate(payload)
      response = http.request(request)
      body = (JSON.parse(response.body, symbolize_names: true) rescue nil)
      raise Failed, "#{response.code} from the Mini" unless body.is_a?(Hash)
      raise Failed, body[:error].to_s unless body[:ok]

      body
    rescue Net::OpenTimeout, Net::ReadTimeout, SystemCallError, IOError => e
      raise Failed, "#{e.class}: #{e.message}"
    end
  end
end
