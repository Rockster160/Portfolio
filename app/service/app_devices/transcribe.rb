module AppDevices
  # Words from a stretch of audio the watch recorded for a voice hot link. The
  # watch sends each stretch as soon as a pause ends it, so the words show up
  # while the rest is still being said, and `prompt` is what was heard before
  # it, so a sentence split across two stretches reads as one.
  module Transcribe
    module_function

    MODEL = "gpt-4o-mini-transcribe".freeze
    # A stretch is a few seconds of speech, so anything slower than this is a
    # connection that has stopped answering.
    TIMEOUT_SECONDS = 30
    # The model's own limit on what it's handed before the audio.
    PROMPT_CHARS = 800

    Failed = Class.new(StandardError)

    def call(user, file, prompt: nil)
      response = client.audio.transcribe(
        parameters: {
          model:  MODEL,
          file:   File.open(file.path, "rb"),
          prompt: prompt.to_s.last(PROMPT_CHARS).presence,
        }.compact,
      )
      record_usage(user, response["usage"])
      response["text"].to_s.squish
    rescue Faraday::Error => e
      raise Failed, "Couldn't hear that: #{e.message}"
    end

    # Billed per token like a turn, with the audio as input tokens.
    def record_usage(user, usage)
      return if usage.blank?

      result = {
        model: MODEL,
        usage: { input_tokens: usage["input_tokens"], output_tokens: usage["output_tokens"] },
      }
      FamiliarUsage.record!(result, user: user, kind: :voice_transcribe)
    rescue StandardError => e
      Rails.logger.warn("[Transcribe] usage record failed: #{e.class}: #{e.message}")
    end

    def client
      ::OpenAI::Client.new(request_timeout: TIMEOUT_SECONDS, log_errors: Rails.env.development?)
    end
  end
end
