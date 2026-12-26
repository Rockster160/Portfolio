require "net/http"
require "json"
require "socket"
require "timeout"
require "uri"

# Rails → the Byte server on each Mac (~/code/Byte). Keeps the HTTP call site
# in one place so we can swap transports (worker, queue, tunnel) without
# touching the controller.
#
# Two Macs run the same Byte server: the Mini, which is always on and carries
# the Claude threads, and the laptop, which carries shell threads and the
# desk-side things (Mac commands, terminal-pet, Mail.app). A conversation's
# `machine` says which one its calls go to (see Conversation).
#
# Config via env:
#   MAC_AGENT_URL     — base URL of the Mini's server
#   MAC_AGENT_LAPTOP_URL    — base URL of the laptop's server
#   MAC_AGENT_SECRET  — shared secret; sent as X-Mac-Agent-Secret header to both
module MacAgent
  module_function

  DEFAULT_URL = "http://localhost:8788".freeze
  TIMEOUT_SECONDS = 5

  # Both Macs sit behind the house's one public IP, so the router tells them
  # apart by port: each external port forwards to that Mac's 8788.
  PORTS = {
    mini:   8788,
    laptop: 8789,
  }.freeze

  URL_ENV = {
    mini:   "MAC_AGENT_URL",
    laptop: "MAC_AGENT_LAPTOP_URL",
  }.freeze

  NAMES = {
    mini:   "the Mac Mini",
    laptop: "the laptop",
  }.freeze

  # How a Mac is named to a person, as in "couldn't reach the laptop".
  def name_of(machine)
    NAMES.fetch(machine.to_sym)
  end

  # Named things the Mac can do, and what to tell Familiar each one is for.
  #
  # This hash is the WHOLE registry as far as Rails is concerned: it builds the
  # `mac_command` talent's enum and its description at registration time, so
  # nothing ever asks the Mac what it can do. Discovering the list over HTTP
  # would put a network round trip — and a machine that might be asleep — in
  # front of every turn, including the overwhelming majority that never touch it.
  #
  # What actually RUNS lives on the Mac (~/code/Byte/mac_commands.rb), and only
  # the NAME crosses the wire. That server is port-forwarded from the internet,
  # so an endpoint taking a shell string would be remote code execution behind a
  # shared secret. Adding a command means editing both files; a name that exists
  # on only one side is inert rather than dangerous.
  MAC_COMMANDS = {
    dark_monitors:      "Put the Mac's displays to sleep - 'dark monitors', 'turn the monitors off', " \
                   "'kill the screens'. The machine keeps running; only the displays go dark.",
    wake_monitors:      "Turn the Mac's displays back on - 'monitors on', 'turn the monitors on', " \
                   "'wake the laptop', 'screens back on'. The undo of dark_monitors.",
    mac_ping:           "Check the Mac is awake and can actually run something. Use when they " \
                   "ask whether it's up, or when they want to test that this talent works. " \
                   "Changes nothing.",
    spotify_play_pause: "Play or pause Spotify on the Mac - 'pause the music', 'play Spotify', " \
                        "'resume my music'. One toggle, so it answers with whether it ended up " \
                        "playing or paused; pass that on.",
  }.freeze

  # Hard ceiling on a Mac command, wall clock, including connect. Five seconds
  # is far longer than any of these need — they're desk actions that finish in
  # milliseconds — and past that the useful conclusion is "the Mac isn't there",
  # not "wait longer". Familiar is holding a turn open on this, so a slow answer
  # costs the person exactly as much as a missing one.
  COMMAND_TIMEOUT_SECONDS = 5

  # Resolution order, per machine:
  # 1. its URL_ENV variable — explicit override for staging / tunnels
  # 2. `DataStorage[:local_ip]` — the house's public IP, refreshed by the
  #    `webhooks/local_ping` job (same source Tesla uses), on that machine's
  #    PORTS entry, which the router forwards to the Mac's LAN IP
  # 3. `localhost:8788` — dev fallback (Rails and the Mac server share a host)
  def base_url(machine=:mini)
    machine = machine.to_sym
    env_val = clean_url(env(URL_ENV.fetch(machine)))
    return env_val if env_val.present?

    ip = ::DataStorage[:local_ip]
    return "http://#{ip}:#{PORTS.fetch(machine)}" if ip.present?

    DEFAULT_URL
  end

  # Defensive: strips wrapping quotes and inline `# comments` that
  # sometimes leak in via poorly-parsed .env lines. Without this,
  # `MAC_AGENT_URL='http://localhost:8788' # LOCAL ONLY` becomes an
  # invalid URI that fails every message with URI::InvalidURIError.
  def clean_url(raw)
    return nil if raw.nil?

    raw.to_s
       .sub(/\s+#.*\z/, "")     # strip trailing " # comment"
       .strip
       .gsub(/\A['"]|['"]\z/, "")  # strip wrapping quotes
       .strip
  end

  def secret
    env("MAC_AGENT_SECRET").to_s
  end

  def env(name)
    ENV[name].presence
  end

  # Every request to a Mac carries the shared secret in this header, as every
  # request from one does.
  def json_headers
    {
      "Content-Type"       => "application/json",
      "X-Mac-Agent-Secret" => secret,
    }
  end

  # Kick off downstream handling for a user-sent message. Non-blocking as
  # far as the caller cares: the local server is expected to accept the
  # request quickly and stream a response back via /webhooks/familiar.
  #
  # `conversation:` carries the per-thread dispatch mode + persisted
  # metadata (bash cwd, claude session id, adopted-session hint) so the
  # Mac can route without a Rails round-trip.
  #
  # NOTE: this is the claude / terminal path ONLY. Familiar used to come through
  # here too, carrying a context snapshot and tool override for the Mac to hand
  # to `claude -p`; it now runs entirely in Rails (Familiar::Oracle::Turn) and never
  # reaches the Mac. Do not reintroduce Familiar-specific payload here.
  def deliver(message, conversation: nil)
    uri = URI.join(base_url(conversation&.machine || :mini), "/familiar/incoming")
    req = Net::HTTP::Post.new(uri, json_headers)

    payload = {
      message_id:      message.id,
      user_id:         message.user_id,
      body:            message.body,
      metadata:        message.metadata,
      conversation_id: conversation&.id || message.conversation_id,
      conversation:    conversation ? conversation_payload(conversation) : nil,
      # Images the person attached, as {filename, content_type, url} with a
      # short-lived directly-fetchable URL. The Mac downloads each to a temp
      # file and points the Claude turn at it (Claude Code can Read image
      # files). Empty for the overwhelming majority of turns.
      attachments:     message.model_image_sources,
    }

    req.body = JSON.generate(payload)

    Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http|
      http.request(req)
    }
  rescue => e
    Rails.logger.warn("[MacAgent] local deliver failed: #{e.class}: #{e.message}")
    nil
  end

  # Run one of MAC_COMMANDS on the Mac and wait for the result.
  #
  # Raises rather than returning nil on every failure path, because the only
  # caller is a Familiar talent: a raise becomes "couldn't do that one" on the
  # activity chip, while a nil would read as success and let Familiar tell someone
  # their monitors are off when the Mac never answered.
  #
  # Always the laptop: these act on the desk the person is sitting at.
  def run_command(name)
    raise "#{name} isn't a Mac command I have" unless MAC_COMMANDS.key?(name.to_s.to_sym)

    uri = URI.join(base_url(:laptop), "/familiar/command")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate({ name: name })

    # Net::HTTP's timeouts are per-phase and read_timeout restarts on every
    # chunk, so a server that trickles can outlive them indefinitely. The outer
    # bound is what actually guarantees the ceiling.
    res = Timeout.timeout(COMMAND_TIMEOUT_SECONDS) {
      Net::HTTP.start(uri.hostname, uri.port,
        use_ssl: uri.scheme == "https", open_timeout: COMMAND_TIMEOUT_SECONDS, read_timeout: COMMAND_TIMEOUT_SECONDS,
      ) { |http| http.request(req) }
    }

    body = JSON.parse(res.body) rescue {}
    raise(body["error"].presence || "the Mac said no (#{res.code})") unless res.is_a?(Net::HTTPSuccess)

    body.symbolize_keys
  rescue Timeout::Error, Net::OpenTimeout, Net::ReadTimeout, SystemCallError, SocketError, IOError => e
    Rails.logger.warn("[MacAgent] run_command #{name} failed: #{e.class}: #{e.message}")
    raise "couldn't reach the laptop - it may be asleep"
  end

  # Hang a Gmail label on one message, found by its Message-ID, so mail the
  # board has already filed is easy to spot and clear by hand.
  #
  # It does NOT archive it and does NOT mark it read. Archiving in Gmail means
  # removing the INBOX label, which Mail.app cannot do - see mail_label.rb on
  # the Mac for the whole finding. Marking it read without archiving turned out
  # to be worse than doing nothing: an unread mail is bold and gets noticed.
  #
  # Its own ceiling rather than COMMAND_TIMEOUT_SECONDS, because that five
  # seconds is sized for desk actions that finish in milliseconds and this is a
  # GUI app that may be mid-sync. Nothing is waiting on it: LabelMailWorker runs
  # it, never the tap.
  #
  # Returns the Mac's own answer - `{ ok:, state:, note: }`, where `state` is
  # "labelled", "absent" or "nolabel" - or `{ ok: false, error: }`. Never
  # raises: the Ardesian side has already happened by the time this runs, and a
  # sleeping Mac must not undo it or retry forever.
  #
  # Always the laptop, which is where Mail.app is signed in.
  MAIL_TIMEOUT_SECONDS = 25

  def label_mail(message_id:)
    id = message_id.to_s.strip
    return { ok: false, error: "no message id" } if id.empty?

    uri = URI.join(base_url(:laptop), "/familiar/label_mail")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate({ message_id: id })

    res = Timeout.timeout(MAIL_TIMEOUT_SECONDS) {
      Net::HTTP.start(uri.hostname, uri.port,
        use_ssl: uri.scheme == "https",
        open_timeout: MAIL_TIMEOUT_SECONDS, read_timeout: MAIL_TIMEOUT_SECONDS,
      ) { |http| http.request(req) }
    }

    body = JSON.parse(res.body) rescue {}
    return body.symbolize_keys if res.is_a?(Net::HTTPSuccess)

    { ok: false, error: body["error"].presence || "the Mac said no (#{res.code})" }
  rescue Timeout::Error, Net::OpenTimeout, Net::ReadTimeout, SystemCallError, SocketError, IOError => e
    Rails.logger.warn("[MacAgent] label_mail failed: #{e.class}: #{e.message}")
    { ok: false, error: "couldn't reach the laptop - it may be asleep" }
  end

  # Several App Store Connect calls in a row on the laptop, each a second or two.
  TESTFLIGHT_TIMEOUT_SECONDS = 100
  # Net::OpenTimeout and Net::ReadTimeout are Timeout::Errors.
  UNREACHABLE = [Timeout::Error, SystemCallError, SocketError, IOError].freeze

  # Adds someone to an iPhone app's TestFlight, or adds whoever has accepted
  # their invite since (`action: :sync`). Always the laptop, the one Mac with
  # the App Store Connect key (~/code/Byte/testflight_testers.rb).
  #
  # Returns the script's answer, `{ ok:, state:, testing: }`, or
  # `{ ok: false, error: }`. Never raises.
  def testflight(app:, action:, email: nil, first_name: nil, last_name: nil)
    uri = URI.join(base_url(:laptop), "/familiar/testflight")
    req = Net::HTTP::Post.new(uri, json_headers)
    payload = {
      app:        app,
      action:     action,
      email:      email,
      first_name: first_name,
      last_name:  last_name,
    }
    req.body = JSON.generate(payload.compact)

    res = Timeout.timeout(TESTFLIGHT_TIMEOUT_SECONDS) {
      Net::HTTP.start(
        uri.hostname,
        uri.port,
        use_ssl:      uri.scheme == "https",
        open_timeout: 10,
        read_timeout: TESTFLIGHT_TIMEOUT_SECONDS,
      ) { |http| http.request(req) }
    }

    body = JSON.parse(res.body) rescue {}
    return body.symbolize_keys if res.is_a?(Net::HTTPSuccess)

    { ok: false, error: body["error"].presence || "the laptop said no (#{res.code})" }
  rescue *UNREACHABLE => e
    Rails.logger.warn("[MacAgent] testflight failed: #{e.class}: #{e.message}")
    { ok: false, error: "couldn't reach the laptop" }
  end

  # Tell terminal-pet, on the Mac, that something happened: `pet(:feed, 10)`
  # when a drink or a meal is logged, `pet(:ack, "memory", "Portfolio")` when a
  # row comes off the Claude list. A verb and its words, never a line - the Mac
  # allowlists both (see ~/code/Byte/pet.rb).
  #
  # Returns the Mac's answer, `{ ok:, sent:, reply: }`, or `{ ok: false, error: }`.
  # Never raises: the pet is a toy watching the real thing, and a sleeping Mac
  # must not fail the event it was told about. Always the laptop, whose
  # terminal the pet lives in.
  def pet(verb, *words)
    uri = URI.join(base_url(:laptop), "/familiar/pet")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate({ verb: verb, words: words.flatten.map(&:to_s) })

    res = Timeout.timeout(COMMAND_TIMEOUT_SECONDS) {
      Net::HTTP.start(uri.hostname, uri.port,
        use_ssl: uri.scheme == "https",
        open_timeout: COMMAND_TIMEOUT_SECONDS, read_timeout: COMMAND_TIMEOUT_SECONDS,
      ) { |http| http.request(req) }
    }

    body = JSON.parse(res.body) rescue {}
    return body.symbolize_keys if res.is_a?(Net::HTTPSuccess)

    { ok: false, error: body["error"].presence || "the Mac said no (#{res.code})" }
  rescue Timeout::Error, Net::OpenTimeout, Net::ReadTimeout,
         SystemCallError, SocketError, IOError => e
    Rails.logger.warn("[MacAgent] pet #{verb} failed: #{e.class}: #{e.message}")
    { ok: false, error: "couldn't reach the laptop - it may be asleep" }
  end

  # Ask the Mac to enumerate the Claude Code sessions on disk for a given
  # conversation's cwd. Returns the parsed JSON array, or nil if the Mac
  # is unreachable.
  def list_claude_sessions(conversation_id:, machine:)
    path = "/familiar/claude_sessions?conversation_id=#{conversation_id.to_i}"
    uri  = URI.join(base_url(machine), path)
    req = Net::HTTP::Get.new(uri, "X-Mac-Agent-Secret" => secret)

    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }

    return nil unless res.is_a?(Net::HTTPSuccess)
    JSON.parse(res.body)["sessions"]
  rescue => e
    Rails.logger.warn("[MacAgent] list_claude_sessions failed: #{e.class}: #{e.message}")
    nil
  end

  # Rails → Mac: point a conversation's shell and Claude turns at a directory.
  #
  # The Mac normally owns cwd (a `!cd` moves it, and the Mac reports back), and
  # this doesn't change that — it's the one case where the decision is made
  # somewhere the Mac can't see: the new-conversation modal on a phone, and
  # `/cd`. Returns false rather than raising when the Mac is asleep; the value
  # is on the conversation record either way and the Mac seeds from it on the
  # next turn.
  def set_cwd(conversation_id:, cwd:, machine:)
    uri = URI.join(base_url(machine), "/familiar/set_cwd")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate({ conversation_id: conversation_id.to_i, cwd: cwd.to_s })

    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }

    res.is_a?(Net::HTTPSuccess)
  rescue => e
    Rails.logger.warn("[MacAgent] set_cwd failed: #{e.class}: #{e.message}")
    false
  end

  # Rails → Mac: a key tapped on a running shell bubble (⏎, ^C, ^D, tab).
  # Returns whether a command was there to take it; false when the Mac is
  # asleep too, since then nothing is running there either.
  def shell_key(conversation_id:, key:, machine:)
    uri = URI.join(base_url(machine), "/familiar/shell_key")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate({ conversation_id: conversation_id.to_i, key: key.to_s })

    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }

    res.is_a?(Net::HTTPSuccess) && JSON.parse(res.body)["ok"] == true
  rescue => e
    Rails.logger.warn("[MacAgent] shell_key failed: #{e.class}: #{e.message}")
    false
  end

  # Rails → Mac: drop a conversation's Claude session so the next turn starts
  # clean. What `/reset` does, without having to send a message to do it.
  #
  # Needed because the session id lives in the Mac's own state file and Rails
  # can't reach it — clearing `claude_session_id` off the conversation record
  # only removes the FALLBACK, and the Mac prefers its own copy.
  #
  # Sending `/reset` as a message instead would race: /familiar/incoming answers 202
  # and runs the turn on a thread, so a prompt posted straight after can win and
  # land in the session that was supposed to be gone. This answers before it
  # returns.
  #
  # Returns false rather than raising when the Mac is asleep. The caller's next
  # move is to wait for the Mac either way, and a stale session is a worse turn,
  # not a broken one.
  def reset_claude_session(conversation_id:, machine:)
    uri = URI.join(base_url(machine), "/familiar/reset_session")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate({ conversation_id: conversation_id.to_i })

    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }

    res.is_a?(Net::HTTPSuccess)
  rescue => e
    Rails.logger.warn("[MacAgent] reset_claude_session failed: #{e.class}: #{e.message}")
    false
  end

  # Ask a Mac to bring the Mini's copies of Byte, Portfolio and Claude's memory
  # up to date (see ~/code/Byte/sync.rb). It answers before it starts, so true
  # means only that the machine was there to ask.
  def sync(machine)
    uri = URI.join(base_url(machine), "/familiar/sync")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate({})

    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }

    res.is_a?(Net::HTTPSuccess)
  rescue => e
    Rails.logger.warn("[MacAgent] sync on #{machine} failed: #{e.class}: #{e.message}")
    false
  end

  # Tell the Mini something about a `/feature` build (~/code/Byte/builder.rb):
  #   :start    cut its worktree and open its session (title:, request:, ...)
  #   :message  type `text:` into its session, resuming it if it was closed, with
  #             the PR comments it carries (`subjects:`)
  #   :react    set `reaction:` on PR comments (`subjects:`) as ByteSlime: the 👎
  #             for ones that never reached a session
  #   :stop     close the session and keep the work
  #   :finish   its PR was merged or closed (`merged:`); the worktree goes too
  #   :cancel   close its PR and clean up like :finish (`pr_number:`, `branch:`)
  # Builders only run on the Mini.
  def builder(action, build_id:, **fields)
    uri = URI.join(base_url(:mini), "/familiar/builder")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate(fields.merge(action: action, build_id: build_id.to_i))

    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }

    res.is_a?(Net::HTTPSuccess)
  rescue => e
    Rails.logger.warn("[MacAgent] builder #{action} failed: #{e.class}: #{e.message}")
    false
  end

  # Ask the Mini to read these Amazon orders' pages (~/code/Byte/amazon_reader.rb).
  # It answers at once, and what the pages say comes back on its own to
  # /webhooks/familiar/amazon_orders. True when the Mini took the order ids.
  def amazon_read(order_ids)
    uri = URI.join(base_url(:mini), "/familiar/amazon_read")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate({ order_ids: Array(order_ids) })

    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }

    res.is_a?(Net::HTTPSuccess)
  rescue => e
    Rails.logger.warn("[MacAgent] amazon_read failed: #{e.class}: #{e.message}")
    false
  end

  # Hands a recording to the Mini's transcriber (~/code/Byte/transcriptions.rb).
  # It answers as soon as the job is queued and posts the transcript back to
  # /webhooks/transcriptions/:id when it's done. Raises when the Mini didn't
  # take it, so the relay is retried.
  def transcribe(payload)
    uri = URI.join(base_url(:mini), "/familiar/transcribe")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate(payload)

    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }
    raise "the Mini didn't take the recording (#{res.code})" unless res.is_a?(Net::HTTPSuccess)

    true
  end

  # Hands a model to the Mini to slice and upload to the printer
  # (~/code/Byte/model_prints.rb). It answers as soon as the job is queued and posts
  # to /webhooks/model_prints/:id when it's done. Raises when the Mini didn't take
  # it, so the relay is retried.
  def slice(payload)
    uri = URI.join(base_url(:mini), "/familiar/slice")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate(payload)

    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }
    raise "the Mini didn't take the model (#{res.code})" unless res.is_a?(Net::HTTPSuccess)

    true
  end

  # Starting a Claude pane waits for it to print its Remote Control link
  # (Builder::READY_TIMEOUT on the Mini), so this one answers slowly.
  QUESTIONS_TIMEOUT_SECONDS = 75

  # The one standing Claude session on the Mini for questions: found if it's
  # open, resumed or started if not. Returns `{ url: }` with its Remote
  # Control link, or `{ failure:, error: }` saying why there isn't one:
  #   :unreachable  the Mini didn't answer at all
  #   :outdated     its Byte server answered as if it had never heard of the
  #                 action, which is code older than this one still running
  #   :not_ready    it tried, and Claude didn't come up (`error` says why)
  def questions_session
    uri = URI.join(base_url(:mini), "/familiar/builder")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate(action: :questions)

    res = Net::HTTP.start(
      uri.hostname,
      uri.port,
      use_ssl:      uri.scheme == "https",
      open_timeout: TIMEOUT_SECONDS,
      read_timeout: QUESTIONS_TIMEOUT_SECONDS,
    ) { |http| http.request(req) }
    body = (JSON.parse(res.body.to_s) rescue {})
    body = {} unless body.is_a?(Hash)

    url = body["rc_url"].presence if res.is_a?(Net::HTTPSuccess)
    return { url: url } if url
    return { failure: :outdated } if res.is_a?(Net::HTTPNotFound)

    { failure: :not_ready, error: body["error"].presence }
  rescue StandardError => e
    Rails.logger.warn("[MacAgent] questions session failed: #{e.class}: #{e.message}")
    { failure: :unreachable }
  end

  # Each sign-in step waits on Claude in a pane on the Mini.
  SIGN_IN_TIMEOUT_SECONDS = 60

  # Sign Claude on the Mini back in (~/code/Byte/sign_in.rb). `:start` answers `{ url: }`, the
  # claude.ai page to approve the sign-in on; `:code`, with the code that page shows, answers
  # `{ ok: true }` once Claude has taken it. Either answers `{ error: }` saying why not.
  def sign_in(step, code: nil)
    uri = URI.join(base_url(:mini), "/familiar/sign_in")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate({ action: step, code: code }.compact)

    res = Net::HTTP.start(
      uri.hostname,
      uri.port,
      use_ssl:      uri.scheme == "https",
      open_timeout: TIMEOUT_SECONDS,
      read_timeout: SIGN_IN_TIMEOUT_SECONDS,
    ) { |http| http.request(req) }
    body = (JSON.parse(res.body.to_s) rescue {})
    body = {} unless body.is_a?(Hash)

    if res.is_a?(Net::HTTPNotFound)
      return { error: "Byte on the Mini is running older code without sign-in. Restart it." }
    end
    unless res.is_a?(Net::HTTPSuccess)
      return { error: body["error"].presence || "The Mini didn't say why." }
    end

    { url: body["url"].presence, ok: body["ok"] == true }.compact
  rescue StandardError => e
    Rails.logger.warn("[MacAgent] sign_in #{step} failed: #{e.class}: #{e.message}")
    { error: "The Mini didn't answer. Is it awake and is Byte running?" }
  end

  # Is the Mac actually up right now? Used before scheduling work onto it, so a
  # sleeping machine becomes "try again later" rather than a failed message
  # sitting in a thread.
  def awake?(machine=:mini)
    uri = URI.join(base_url(machine), "/health")
    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(Net::HTTP::Get.new(uri)) }

    res.is_a?(Net::HTTPSuccess) && res.body.to_s.include?("\"ok\":true")
  rescue => e
    Rails.logger.warn("[MacAgent] health check failed: #{e.class}: #{e.message}")
    false
  end

  def conversation_payload(conversation)
    {
      id:         conversation.id,
      mode:       conversation.mode,
      name:       conversation.display_name,
      # The name someone typed, without the mode-name fallback, so a Claude
      # session is named after it (`cn <name>`) only when there is one.
      given_name: conversation.name,
      metadata:   conversation.metadata,
    }
  end

  # Rails → Mac: user has decided on an action-request. Mac wakes any
  # PreToolUse hook blocking on that request_id so Claude Code proceeds.
  # The five attributes the Mac needs, read on whatever connection the caller
  # already holds. Split out from the notify below so a caller running this in
  # a detached thread can gather them BEFORE the thread starts.
  def action_decision_payload(action)
    {
      request_id: action.request_id,
      decision:   action.decision,
      state:      action.state,
      kind:       action.kind,
      tool_name:  action.talent_name,
    }
  end

  # Takes the plain hash from `action_decision_payload`, never the record.
  # Touching ActiveRecord here would check out a pooled connection and hold it
  # for the full length of the HTTP call — and this call exists precisely for
  # the case where the Mac is unreachable and it hangs to the timeout.
  def notify_action_decision(payload, machine:)
    uri = URI.join(base_url(machine), "/familiar/action_decision")
    req = Net::HTTP::Post.new(uri, json_headers)
    req.body = JSON.generate(payload)

    Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |http| http.request(req) }
  rescue => e
    Rails.logger.warn("[MacAgent] notify_action_decision failed: #{e.class}: #{e.message}")
    nil
  end

  def valid_secret?(header_value)
    expected = secret
    return true if expected.empty? && Rails.env.development?

    header_value.present? && ActiveSupport::SecurityUtils.secure_compare(header_value.to_s, expected)
  end

  # =========================================================================
  # Connectivity diagnostics.
  #
  # Runs every layer of the Rails → Mac path in order, prints a labelled
  # report, and appends a best-guess diagnosis based on the first failing
  # check. Returns the structured result so it's also programmable.
  #
  #   MacAgent.ping            # both Macs
  #   MacAgent.ping(:laptop)
  # =========================================================================

  def ping(machine=nil)
    machines = machine ? [machine.to_sym] : PORTS.keys
    machines.to_h { |each_machine|
      checks = [
        check_secret,
        check_env_url(each_machine),
        check_local_ip,
        check_base_url(each_machine),
        check_tcp(each_machine),
        check_health(each_machine),
      ]
      diagnosis = diagnose(checks, each_machine)
      print_report(checks, diagnosis, each_machine)
      [each_machine, { checks: checks, diagnosis: diagnosis }]
    }
  end

  # ---------- individual checks ----------

  def check_secret
    s = secret
    if s.empty?
      { name: "MAC_AGENT_SECRET", status: :fail, note: "unset — server will reject every request as 401" }
    else
      { name: "MAC_AGENT_SECRET", status: :pass, value: "#{s.length} chars" }
    end
  end

  def check_env_url(machine)
    name = "#{URL_ENV.fetch(machine)} (env override)"
    v = env(URL_ENV.fetch(machine))
    if v.nil? || v.empty?
      { name: name, status: :pass, value: "unset (auto-detect)" }
    elsif v.include?("localhost") || v.include?("127.0.0.1")
      { name: name, status: :warn, value: v, note: "points at loopback; in prod this reaches the web server, not the Mac" }
    else
      { name: name, status: :pass, value: v }
    end
  end

  def check_local_ip
    ip = ::DataStorage[:local_ip]
    if ip.blank?
      { name: "DataStorage[:local_ip]", status: :fail, note: "unset — Mac's local_ping never landed. Confirm the local_ping worker is running on the Mac and hitting /webhooks/local_ping as User.me." }
    elsif ip !~ /\A\d{1,3}(\.\d{1,3}){3}\z/
      { name: "DataStorage[:local_ip]", status: :warn, value: ip, note: "doesn't look like an IPv4 address" }
    else
      { name: "DataStorage[:local_ip]", status: :pass, value: ip }
    end
  end

  def check_base_url(machine)
    { name: "Resolved base_url", status: :pass, value: base_url(machine) }
  rescue => e
    { name: "Resolved base_url", status: :fail, note: "#{e.class}: #{e.message}" }
  end

  def check_tcp(machine)
    uri = URI.parse(base_url(machine))
    started = Time.current
    Socket.tcp(uri.hostname, uri.port, connect_timeout: TIMEOUT_SECONDS) { }
    { name: "TCP #{uri.hostname}:#{uri.port}", status: :pass, value: "#{((Time.current - started) * 1000).round}ms" }
  rescue => e
    { name: "TCP #{uri.hostname}:#{uri.port}", status: :fail, note: "#{e.class}: #{e.message}" }
  end

  def check_health(machine)
    uri = URI.join(base_url(machine), "/health")
    res = Net::HTTP.start(uri.hostname, uri.port,
      use_ssl: uri.scheme == "https", open_timeout: TIMEOUT_SECONDS, read_timeout: TIMEOUT_SECONDS,
    ) { |h| h.request(Net::HTTP::Get.new(uri)) }

    body = res.body.to_s
    if res.code == "200" && body.include?("\"ok\":true")
      { name: "GET /health", status: :pass, value: body.strip }
    elsif res.code == "200"
      { name: "GET /health", status: :warn, value: "#{res.code} #{body[0, 120]}", note: "200 OK but response doesn't look like Byte's server — some other service may be answering on that port" }
    else
      { name: "GET /health", status: :warn, value: "#{res.code} #{body[0, 120]}", note: "non-200 response" }
    end
  rescue => e
    { name: "GET /health", status: :fail, note: "#{e.class}: #{e.message}" }
  end

  # ---------- diagnosis ----------

  # Look for the first failing check and translate the specific failure into
  # a targeted next-action hint. Falls through to a generic hint if nothing
  # specific matches.
  def diagnose(checks, machine)
    env_name = URL_ENV.fetch(machine)
    port     = PORTS.fetch(machine)
    fail_or_warn = checks.detect { |c| c[:status] == :fail } ||
                   checks.detect { |c| c[:status] == :warn }
    return "All checks passed — connectivity is healthy." if fail_or_warn.nil?

    note = fail_or_warn[:note].to_s
    case fail_or_warn[:name]
    when "MAC_AGENT_SECRET"
      "Set MAC_AGENT_SECRET in the Rails env to match the value the Mac server reads. Both processes must share it."
    when "#{env_name} (env override)"
      "Remove #{env_name} from the env so DataStorage[:local_ip] is used. In prod, localhost is the web server, not the Mac."
    when "DataStorage[:local_ip]"
      "Confirm the local_ping worker on the Mac is running and hitting POST /webhooks/local_ping with an authenticated session for User.me."
    else
      case note
      when /ECONNREFUSED/
        "TCP-level rejection: server isn't listening on that port. Confirm `ruby ~/code/Byte/server.rb` is running on #{name_of(machine)} and bound to 0.0.0.0 (check `lsof -iTCP:8788 -sTCP:LISTEN`)."
      when /OpenTimeout|ETIMEDOUT|EHOSTUNREACH/
        "Route blocked between prod and #{name_of(machine)}. Verify: (a) router forward for #{port} → its LAN IP:8788, (b) router source-IP ACL matches prod's egress IP, (c) macOS Application Firewall isn't blocking the ruby process, (d) it isn't asleep."
      when /getaddrinfo|SocketError/
        "Hostname resolution failed. If #{env_name} is set to a hostname, confirm DNS resolves it from the prod host."
      when /401|unauthorized/i
        "Server up, secret mismatch. MAC_AGENT_SECRET on Rails must match what the Mac server reads."
      else
        "First failing step: #{fail_or_warn[:name]} — #{note.presence || 'inspect the check result for detail'}."
      end
    end
  end

  # ---------- output ----------

  def print_report(checks, diagnosis, machine)
    puts
    puts "== Byte connectivity check: #{name_of(machine)} =="
    checks.each { |c|
      marker = case c[:status]
      when :pass then "\e[32m✓\e[0m"
      when :warn then "\e[33m!\e[0m"
      when :fail then "\e[31m✗\e[0m"
      end
      line = "  #{marker} #{c[:name]}"
      line << " — #{c[:value]}" if c[:value]
      line << "  (#{c[:note]})" if c[:note]
      puts line
    }
    puts "---"
    puts "Diagnosis: #{diagnosis}"
    puts
  end
end
