module Familiar
  module Oracle
    # Transport for one Familiar turn against the OpenAI Responses API.
    #
    # This is deliberately the ONLY object in the Familiar pipeline that knows
    # about HTTP, SSE framing, or OpenAI's event vocabulary. Everything above
    # it works in terms of the two semantic events yielded here, which is what
    # lets Familiar::Oracle::Turn be tested against a fake client with no network.
    #
    # Yields, in stream order:
    #   { type: :text_delta, text: "..." }
    #   { type: :tool_call, name: :complete_chore, call_id: "...", arguments: {} }
    #
    # Returns:
    #   { ok:, text:, tool_calls: [], response_id:, error:, error_kind:, model:, usage: }
    class Client
      # Responses-API function tools are FLAT (type/name/description/parameters
      # at the top level). Chat Completions nests them under `function`; that
      # shape 400s here. See Familiar::Talents.function_schemas.
      ENDPOINT = "/responses".freeze

      # SSE event names we act on. Everything else (reasoning summaries, item
      # lifecycle bookkeeping, output_text.done) is ignored on purpose: the
      # deltas already carried the text, and output_item.done already carried
      # complete tool-call arguments.
      TEXT_DELTA = "response.output_text.delta".freeze
      ITEM_DONE  = "response.output_item.done".freeze
      COMPLETED  = "response.completed".freeze
      FAILED     = "response.failed".freeze
      INCOMPLETE = "response.incomplete".freeze
      ERROR      = "error".freeze

      DEFAULT_MODEL = "gpt-5.4-mini".freeze

      # Sending no `reasoning` parameter is NOT the same as asking for a little
      # reasoning: 53 consecutive prod calls came back with literally zero
      # reasoning tokens, so Familiar was answering entirely off the cuff.
      #
      # `low` is measured, not assumed. Against "just got back from a walk with
      # the puppy" - the phrasing that had been dropping its complete_chore call
      # roughly half the time - the three settings ran:
      #
      #   no parameter  2/4 called, ~3s
      #   medium        1/4 called, ~6s      (and 2/3 on cases that were 3/3)
      #   low           7/7 called, ~3s
      #
      # More reasoning made tool-calling WORSE and doubled latency, which is
      # counterintuitive enough to be worth writing down: a bigger budget seems
      # to get spent deliberating toward a conversational answer rather than
      # acting. Raise this only with numbers in hand.
      DEFAULT_REASONING_EFFORT = ENV.fetch("FAMILIAR_GPT_REASONING", "low").freeze

      # Faraday's timeout is per-READ, not wall clock: as long as bytes keep
      # arriving it never fires. This is the backstop for a stream that goes
      # completely silent. For a stream that merely trickles, see the deadline.
      TIMEOUT_SECONDS = 120

      # Raised when a turn blows its wall-clock budget. Carries whatever had
      # already streamed, so a slow-but-useful reply isn't thrown away.
      DeadlineExceeded = Class.new(StandardError)

      attr_reader :model

      # `reasoning_effort: nil` omits the parameter entirely, which is what a
      # mechanical call (compaction) wants - it has no judgement to exercise.
      def initialize(model: nil, timeout: TIMEOUT_SECONDS, reasoning_effort: DEFAULT_REASONING_EFFORT)
        @model            = model.presence || ENV.fetch("FAMILIAR_GPT_MODEL", DEFAULT_MODEL)
        @timeout          = timeout
        @reasoning_effort = reasoning_effort.presence
      end

      # Is the account usable? One real, deliberately tiny call — the thing an
      # outage is waiting on is the provider accepting a request, and nothing
      # short of making one can answer that. Asking whether enough time has
      # passed is how a companion comes back saying it's fine when it isn't.
      #
      # Cheapest shape available: no tools, no reasoning, one token of output.
      # An empty reply still counts, because the failure being tested for is the
      # request being REJECTED, not what came back.
      PING_INSTRUCTIONS = "Reply with the single word: ok".freeze

      # A turn that produced neither prose nor a tool call. Named because one
      # caller has to be able to tell it apart from a real failure: a check-in
      # is ASKED to say nothing when nothing needs asking, and reaching the one
      # branch its seed most wants it to reach is not something to apologise
      # for. See Turn#said_nothing_on_purpose?.
      EMPTY_TURN = "model returned no text and no tool calls".freeze

      ACCOUNT_STATUSES = [401, 402, 403].freeze
      QUOTA_RX = /insufficient[_ ]quota|no credits|billing|payment|exceeded your current quota/i

      def ping
        # The Responses API rejects an empty `input`, so a ping with no message
        # would never succeed and the house would stay asleep for good.
        input = [{ role: :user, content: "ping" }]
        result = stream(instructions: PING_INSTRUCTIONS, input: input, tools: [])
        # `ok: false` also covers "the model said nothing", which is a perfectly
        # healthy account having a quiet moment. Only an ERROR means still down.
        { ok: result[:error].nil?, error: result[:error], kind: result[:error_kind] }
      end

      # `deadline` is an absolute Time. Checked on every SSE event, which is
      # exactly the case Faraday's read timeout can't see: a stream that keeps
      # dribbling tokens resets the read clock forever. One prod turn ran 3m45s
      # this way and blocked every message behind it on the conversation lock.
      def stream(instructions:, input:, tools: [], deadline: nil, &block)
        # One response can carry SEVERAL message items, and their deltas arrive
        # interleaved with nothing in the text marking the seam. Keyed by part
        # so they're reassembled rather than appended blind (see join_parts).
        parts       = {}
        tool_calls  = []
        response_id = nil
        usage       = nil
        # Locals, not ivars: the handler closes over them, and a reused client
        # instance must not carry an error or a token count from a previous turn
        # into this one.
        stream_error = nil
        stream_kind  = nil

        handler = proc { |event|
          case event["type"]
          when TEXT_DELTA
            delta = event["delta"].to_s
            unless delta.empty?
              key = [event["item_id"], event["content_index"]]
              (parts[key] ||= String.new(encoding: "UTF-8")) << delta
              block&.call({ type: :text_delta, text: delta })
            end
          when ITEM_DONE
            call = extract_tool_call(event["item"])
            if call
              tool_calls << call
              block&.call(call.merge(type: :tool_call))
            end
          when COMPLETED
            response_id = event.dig("response", "id")
            # Usage rides ONLY on the terminal event, and it's authoritative —
            # never try to derive token counts by counting deltas.
            usage = extract_usage(event)
          when FAILED, INCOMPLETE
            response_id  = event.dig("response", "id")
            # A failed or truncated response still consumed tokens and still
            # bills, so capture usage here too rather than only on success.
            usage        = extract_usage(event)
            stream_error = stream_error_message(event)
            stream_kind  = quota_kind(event.dig("response", "error"))
          when ERROR
            stream_error = event["message"].presence || "stream error"
            stream_kind  = quota_kind(event["error"].is_a?(Hash) ? event["error"] : event)
          end

          # Checked AFTER handling, so the event that trips the budget is still
          # kept. Losing a chunk to be a few milliseconds more punctual is a bad
          # trade when the whole point is salvaging a slow reply.
          raise DeadlineExceeded if deadline && Time.current > deadline
        }

        client.responses.create(parameters: request_parameters(
          instructions: instructions, input: input, tools: tools, handler: handler,
        ))

        result(
          text:        join_parts(parts),
          tool_calls:  tool_calls,
          response_id: response_id,
          error:       stream_error,
          error_kind:  stream_kind,
          usage:       usage,
        )
      rescue DeadlineExceeded
        # Keep what we got. Only complete items ever reach us (tool calls arrive
        # on `output_item.done`), so a truncated stream can't yield half-parsed
        # arguments — partial prose is the worst case, and that beats an error
        # bubble.
        #
        # `stream_error` survives because the clock is checked AFTER each event,
        # terminal ones included: a response that failed or came back incomplete
        # and only THEN blew the budget still knows why. Otherwise a turn that
        # failed for its own reasons is blamed on "timed out" with usage sitting
        # on the row — and usage only ever arrives on a terminal event, so
        # something had reached the end and whatever it said was overwritten.
        text = join_parts(parts)
        Rails.logger.warn("[Familiar::Oracle::Client] stream exceeded its deadline; keeping #{text.length} chars")
        {
          ok:          text.present? || tool_calls.any?,
          text:        text,
          tool_calls:  tool_calls,
          response_id: response_id,
          error:       ((stream_error.presence || "timed out") if text.empty? && tool_calls.empty?),
          error_kind:  (stream_kind if text.empty? && tool_calls.empty?),
          model:       model,
          usage:       usage,
        }
      rescue StandardError => e
        # Faraday raises on non-200 (the gem installs :raise_error), so an API
        # rejection lands here rather than arriving as an ERROR event. A rejected
        # request bills nothing, so usage stays nil.
        {
          ok:          false,
          text:        join_parts(parts),
          tool_calls:  tool_calls,
          response_id: response_id,
          error:       describe(e),
          error_kind:  kind_of(e),
          model:       model,
          usage:       usage,
        }
      end

      private

      # The response's message parts as one body.
      #
      # Separated by a blank line, or two separate replies fuse mid-sentence
      # ("...keep an eye on that.Yep, I'm watching...") when every delta is
      # appended blind. Deduped because a response can carry the same sentence
      # verbatim in two of its parts, and reading it twice tells nobody
      # anything.
      def join_parts(parts)
        kept = Set.new
        parts.values.filter_map { |part|
          body = part.strip
          next nil if body.empty?
          next nil unless kept.add?(body.downcase)

          body
        }.join("\n\n")
      end

      def result(text:, tool_calls:, response_id:, error:, usage:, error_kind: nil)
        # A turn that produced neither prose nor a tool call is a failure even
        # with a 200 — there is nothing to show the person and nothing to run.
        empty = text.strip.empty? && tool_calls.empty?
        {
          ok:          error.nil? && !empty,
          text:        text,
          tool_calls:  tool_calls,
          response_id: response_id,
          error:       error || (empty ? EMPTY_TURN : nil),
          error_kind:  (error_kind if error),
          model:       model,
          usage:       usage,
        }
      end

      # Flatten the API's nested usage payload into the shape Pricing and
      # FamiliarUsage both work in. Note what the field names hide: `input_tokens`
      # INCLUDES `cached_tokens`, and `output_tokens` INCLUDES `reasoning_tokens`.
      # Both nested detail objects can be absent on some responses.
      def extract_usage(event)
        raw = event.dig("response", "usage")
        return nil unless raw.is_a?(Hash)

        {
          input_tokens:        raw["input_tokens"].to_i,
          cached_input_tokens: raw.dig("input_tokens_details", "cached_tokens").to_i,
          output_tokens:       raw["output_tokens"].to_i,
          reasoning_tokens:    raw.dig("output_tokens_details", "reasoning_tokens").to_i,
          total_tokens:        raw["total_tokens"].to_i,
        }
      end

      def request_parameters(instructions:, input:, tools:, handler:)
        params = {
          model:        model,
          instructions: instructions,
          input:        input,
          stream:       handler,
          # We rebuild history from Message rows every turn and never use
          # previous_response_id, so there is nothing to gain from server-side
          # retention.
          store:        false,
        }
        params[:tools]     = tools if tools.present?
        params[:reasoning] = { effort: @reasoning_effort } if @reasoning_effort
        params
      end

      # `response.output_item.done` is self-contained for function calls: it
      # carries name, call_id, and the complete arguments string. Using it
      # avoids correlating `output_item.added` against
      # `function_call_arguments.done` by item_id, and it fires as soon as the
      # individual call completes rather than at end of turn.
      def extract_tool_call(item)
        return nil unless item.is_a?(Hash) && item["type"] == "function_call"

        name = item["name"].to_s
        return nil if name.empty?

        args = parse_arguments(item["arguments"])
        return nil if args.nil?

        { name: name.to_sym, call_id: item["call_id"].to_s, arguments: args }
      end

      # Malformed arguments are dropped rather than raised: one bad tool call
      # must not cost the person the rest of a good reply.
      def parse_arguments(raw)
        return {} if raw.nil? || raw.to_s.strip.empty?

        parsed = JSON.parse(raw.to_s)
        parsed.is_a?(Hash) ? parsed : nil
      rescue JSON::ParserError
        Rails.logger.warn(
          "[Familiar::Oracle::Client] unparseable tool arguments: #{raw.to_s[0, 200]}",
        )
        nil
      end

      def stream_error_message(event)
        event.dig("response", "error", "message").presence ||
          event.dig("response", "incomplete_details", "reason").presence ||
          "stream ended #{event["type"]}"
      end

      def describe(exception)
        detail = api_error(exception)&.dig("message")
        detail.presence || "#{exception.class}: #{exception.message}"
      end

      # The `error` object a rejected request came back with, or nil. A body
      # that isn't JSON (a proxy's error page) is left as the String it arrived
      # as, and digging into that raises inside the stream's rescue, losing the
      # rejection and the check for an unusable account with it.
      def api_error(exception)
        response = exception.respond_to?(:response) ? exception.response : nil
        body = response[:body] if response.is_a?(Hash)
        error = body["error"] if body.is_a?(Hash)
        error.is_a?(Hash) ? error : nil
      end

      # Is this the ACCOUNT being unusable, as opposed to one request going
      # wrong? The difference decides whether the house goes to sleep, so it is
      # drawn narrowly: only the failures where the next call is certain to fail
      # the same way.
      #
      #   401/403  the key is rejected
      #   402      payment required
      #   other 4xx  ONLY when it is quota — a 429 that is rate rather than
      #            quota is the account working and being asked too fast, and
      #            sleeping every companion over one burst would be worse than
      #            the burst
      #
      # `insufficient_quota` is what OpenAI returns behind "You have no credits
      # remaining. Add credits to continue using the API at ...", which is the
      # message that goes into the thread as Familiar's reply if nothing catches
      # it. It is read off the error whatever the status, since that is what
      # says the balance is spent.
      def kind_of(exception)
        response = exception.respond_to?(:response) ? exception.response : nil
        return nil unless response.is_a?(Hash)

        status = response[:status].to_i
        return :outage if ACCOUNT_STATUSES.include?(status)
        return nil unless (400..499).cover?(status)

        quota_kind(api_error(exception))
      end

      # A spent balance can also come back inside a stream that opened fine, as
      # an `error` event or a `response.failed` carrying the same error object,
      # so the stream's error is read the same way a rejected request's is.
      def quota_kind(error)
        return nil unless error.is_a?(Hash)

        haystack = [error["type"], error["code"], error["message"]].compact.join(" ")
        (:outage if haystack.match?(QUOTA_RX))
      end

      def client
        # log_errors only in development: it dumps the raw error body, which is
        # useful while iterating, noise in prod, and clutters spec output for
        # the tests that deliberately provoke a 400.
        @client ||= ::OpenAI::Client.new(request_timeout: @timeout, log_errors: Rails.env.development?)
      end
    end
  end
end
