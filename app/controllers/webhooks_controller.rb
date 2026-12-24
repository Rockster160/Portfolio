class WebhooksController < ApplicationController
  skip_before_action :verify_authenticity_token
  # Whoever is on the other end - HASS, a text, a Shortcut - each thing a
  # webhook sets off opens its own interaction: words through Incantation are the
  # person's, an invocation is the background's.
  skip_around_action :open_interaction
  # A GitHub payload is the whole PR, every time. Logged it would bury
  # everything else that request wrote.
  before_action :post_params, except: [:report, :github]
  before_action :none_unless_user, only: [:invoke, :command]
  before_action :none_unless_admin, only: [:battery, :report, :speak, :tesla_local, :sms]
  skip_before_action :pretty_logit, only: [:report] # Lots of data here

  # How long a press stays claimed. Long enough to cover any caller that keeps
  # retrying, short enough that a button pressed twice on purpose still needs
  # two distinct `pressed_at` values, which it always has.
  INVOKE_REPLAY_WINDOW = 15.minutes

  PUBLIC_WEBHOOK_ATTUNEMENT = "webhook:public".freeze

  def jenkins
    head :ok
  end

  def post
    head :ok
  end

  def auth
    # params[:service] # tesla_api, venmo_api, etc...
    # Find the Oauth for the issuer or other token, then find the current_user (maybe signed in?)
    # ::Oauth::MyApi.new(current_user).code = params[:code]
    # if params[:issuer] == "https://auth.tesla.com/oauth2/v3"
    #   # FIXME: Should look up the user based on issuer or secret or something...
    #   ::TeslaControl.me.code = params[:code]
    # end

    case params[:service].to_s.to_sym
    when :tesla_api
      # OAuth redirect for Tesla. Decode state JWT to find the bound user
      # (will only succeed for state values that were signed by THIS env's
      # secret — dev-signed states fall through and the wizard handles them
      # by code paste). Exchange routes through the home relay via the
      # overridden code= in Oauth::TeslaApi, then clears the disabled flag.
      api = ::Oauth::TeslaApi.from_jwt(params[:state])
      if api && params[:code].present?
        api.code = params[:code]
        if api.access_token.present?
          ::DataStorage[:tesla_forbidden] = false
          flash[:notice] = "Tesla connected — access_token cached."
        else
          flash[:alert] = "Tesla rejected the auth code."
        end
        return redirect_to(root_path)
      end
    when :spotify_api
      ::Oauth::SpotifyApi.from_jwt(params[:state])&.code = params[:code] if params[:code].present?
    when :google_api
      # Google bounces the user back here after consent. Always end on the
      # connect page — either ready to pick calendars (happy path) or with
      # a clear error flash so the user knows to retry.
      api = ::Oauth::GoogleApi.from_jwt(params[:state])
      if params[:error].present?
        flash[:alert] = "Google connection cancelled: #{params[:error]}"
      elsif api.blank?
        flash[:alert] = "Google connection failed — please try again."
      elsif params[:code].blank?
        flash[:alert] = "Google didn't return an authorization code — please try again."
      else
        result = (api.code = params[:code])
        if result.nil? || api.google_account.blank?
          flash[:alert] = "Google rejected the connection — please try again."
        else
          flash[:notice] = "Connected #{api.google_account.email} — pick which calendars to bring in below."
        end
      end
      return redirect_to(new_agenda_connection_path)
    end

    render json: params
  end

  # /arcana/webhook
  def command
  end

  # /arcana/webhook
  def arcana_webhook
    json_params.each do |key, data|
      invoke_scope(key, data)
    end

    head :ok
  end

  # /arcana/invoke/:scope
  # The scope can be named in the path, as `?scope=`, or as a `scope` key in the body.
  def invoke
    if json_params.key?(:scope)
      scope, from_scope = ::Arcana::InvokeString.parse(json_params[:scope])
      data = json_params[:data].presence || json_params.except(:scope).deep_merge(from_scope)
      invoke_scope(scope, data) unless replayed_invocation?(scope, data)
    else
      json_params.each do |scope, data|
        invoke_scope(scope, data) unless replayed_invocation?(scope, data)
      end
    end

    head :ok
  end

  # /arcana/cast
  # Signed in, any of your own spells. Not signed in, only a spell whose attunement
  # is `webhook:public` - for a service that signs its body but can't log in.
  # Nothing here checks that signature: the spell does, from `headers` and the
  # raw `body` (String.hmac), so it has to refuse what it can't verify.
  def cast_spell
    return cast_public_spell unless user_signed_in?

    spell = current_user.spells.active.enabled.find_by(uuid: params[:uuid])

    if spell.present?
      exe = spell.match_run(
        :webhook, webhook_data,
        force: true, auth: arcana_auth_type, auth_id: arcana_auth_id
      )

      if exe.nil?
        render json: {
          data:   nil,
          spell:  nil,
          notice: "Spell found, but input data does not match its attunement.",
        }
      else
        render json: { data: spell.last_result, spell: spell.serialize_with_cast_log }
      end
    else
      render json: { data: nil, spell: nil, notice: "No spell found by that uuid." },
        status: :not_found
    end
  end

  # Only the spell's return value goes back. An anonymous caller is not shown the
  # spell, and an unknown uuid looks the same as a refused one.
  def cast_public_spell
    spell = ::Spell.active.enabled.find_by(uuid: params[:uuid], attunement: PUBLIC_WEBHOOK_ATTUNEMENT)
    return head :no_content if spell.nil?

    spell.match_run(:webhook, webhook_data, force: true, auth: :webhook)
    render json: { data: spell.last_result }
  end

  def tesla_local
    api = ::Oauth::TeslaApi.new(User.me)
    api.access_token = params[:access_token] if params[:access_token].present?
    api.refresh_token = params[:refresh_token] if params[:refresh_token].present?
    DataStorage[:tesla_forbidden] = false

    TeslaCommand.quick_command(:reload)
    ::PrettyLogger.info("[Reloaded Tesla Connection]")

    head :ok
  end

  def tesla_telemetry
    unless request.local? || request.remote_ip == "127.0.0.1"
      return head :forbidden
    end

    TeslaTelemetry.process(json_params)
    head :ok
  end

  # Receiver for Google Calendar events.watch push notifications.
  # Google identifies the channel via headers — there's no body to parse:
  #   X-Goog-Channel-Id        → matches `agendas.watch_channel_id`
  #   X-Goog-Channel-Token     → must equal our derived HMAC for that agenda
  #   X-Goog-Resource-State    → "sync" on the initial handshake; otherwise
  #                              "exists" / "not_exists" for change deliveries
  # Always replies 200 quickly — the actual sync is enqueued.
  def google_calendar
    channel_id = request.headers["X-Goog-Channel-Id"].presence
    token = request.headers["X-Goog-Channel-Token"].presence
    resource_state = request.headers["X-Goog-Resource-State"].to_s
    return head :no_content if channel_id.blank?

    agenda = ::Agenda.google.find_by(watch_channel_id: channel_id)
    return head :no_content if agenda.nil?

    expected = ::GoogleCalendar::WatchManager.token_for(agenda)
    return head :forbidden unless token && expected && ::ActiveSupport::SecurityUtils.secure_compare(token, expected)

    # The "sync" handshake is just Google confirming we're listening — no
    # change to apply. Enqueue a real sync only for content-state deliveries.
    return head :no_content if resource_state == "sync"

    ::GoogleCalendarSyncWorker.perform_async(agenda.id, "webhook")
    head :no_content
  end

  def email
    blob = request.try(:raw_post).to_s
    json = JSON.parse(JSON.parse(blob)&.dig("Message")) || {}
    action = json.dig("receipt", "action") || {}
    bucket = action["bucketName"]
    filename = action["objectKey"]

    ReceiveEmailWorker.perform_async(bucket, filename)

    head :no_content
  end

  # Amazon's reports on the mail we sent (delivered, bounced, ...), by way of
  # SNS. Nothing is read until the message proves it came from SNS. A report
  # for a mail with no row is still answered 200, so SNS doesn't keep retrying.
  def ses_events
    message = MailDeliveries::SnsMessage.new(request.raw_post).verify!
    case message.type
    when "SubscriptionConfirmation" then message.confirm!
    when "Notification" then MailDeliveries::SesEvent.apply(message.payload, ref: message.id)
    end

    head :ok
  rescue MailDeliveries::SnsMessage::Invalid => e
    Rails.logger.warn("[ses_events] refused: #{e.message}")
    head :forbidden
  end

  # Inbound forwarded SMS (e.g. an iOS Shortcut POSTing a forwarded UPS text).
  # Authed as admin via the API key in the Authorization header (see
  # none_unless_admin). Accepts a `text`/`body` param or the raw request body.
  def sms
    text = params[:text].presence || params[:body].presence || request.raw_post.presence
    return head :bad_request if text.blank?

    ReceiveSmsWorker.perform_async(current_user.id, text.to_s)

    head :no_content
  end

  def battery
    data = params.slice(:Phone, :iPad, :Watch, :Pencil, :Trackpad).transform_values { |v|
      { val: v, time: Time.current.to_i }
    }
    json = DataStorage[:device_battery] || {}
    new_data = json.merge(data)
    DataStorage[:device_battery] = new_data
    # -- This will continue to add over and over again until the device is over 50.
    # -- Watch has no way to remove the item.
    # -- Can't monitor if currently charging or not
    # if data.dig(:Phone, :val) <= 50 || data.dig(:Watch, :val) <= 50
    #   @user = User.me
    #   items = []
    #   items << { name: "Charge Phone" } if data.dig(:Phone, :val) <= 50
    #   items << { name: "Charge Watch" } if data.dig(:Watch, :val) <= 50
    #   @user.default_list.add_items(items)
    # end

    ActionCable.server.broadcast(:device_battery_channel, DataStorage[:device_battery])

    head :created
  end

  def local_ping
    return head :ok unless current_user == User.me

    LocalIpManager.record_ping!(request.remote_ip)

    head :ok
  end

  # Posted by the relay process on the home Mac (proxy/listener.rb). Unlike
  # local_ping this answers for THAT machine specifically, which is what lets a
  # proxy alert tell a sleeping Mac apart from a mis-forwarded router. It 401s
  # rather than quietly heading :ok, because a relay that thinks it is checking
  # in while prod records nothing is the exact blind spot this closes.
  def proxy_heartbeat
    return head :unauthorized unless current_user == User.me

    ProxyRequest.record_relay_heartbeat!(
      lan_ip:    params[:lan_ip],
      interface: params[:interface],
    )
    # Costs nothing while healthy, and it is the only moment we KNOW the Mac is
    # alive after an outage — so it is where the recovery attempt belongs.
    TeslaProxyRecoveryWorker.perform_async if DataStorage[:tesla_proxy_unreachable]

    head :ok
  end

  def uptime
    if params[:alertTypeFriendlyName] == "Down"
      User.me.list_by_name(:TODO).add("#{params[:monitorFriendlyName]} DOWN")
    else
      User.me.list_by_name(:TODO).remove("#{params[:monitorFriendlyName]} DOWN")
    end

    ::Arcana.invoke(User.me, :monitor, { channel: :uptime, refresh: true })

    head :no_content
  end

  def report
    now = Time.current.to_i
    stamped = (params[:report]&.to_unsafe_h || {}).transform_values { |data|
      data.is_a?(Hash) ? data.merge(timestamp: now) : data
    }

    ::Arcana.invoke(User.me, :monitor, { channel: :uptime, report: stamped })

    head :no_content
  end

  def list_command
    List.find_and_modify(current_user, params[:command])
  end

  def speak
    SmsWorker.perform_async("3852599640", params[:text])
  end

  # Callback from the Mac agent. Two entry points; both
  # authenticate via X-Mac-Agent-Secret and accept either JSON or
  # multipart/form-data (files[] for attachments).
  #
  # POST /webhooks/familiar         — create a new inbound message
  # PATCH /webhooks/familiar/:id    — update an existing message
  #                                     (streaming chunks, late attachments,
  #                                     terminal state transitions)
  #
  # Simple JSON POST still works exactly as before:
  #   { "user_id": 1, "body": "hi" }
  #
  # Multipart adds files:
  #   files[]=@chart.png, files[]=@log.txt
  #
  # Update accepts a subset of fields; metadata merges (never replaces).
  def familiar_create
    return head :unauthorized unless familiar_authorized?

    user_id = params[:user_id].presence || User.me.id
    user = User.find_by(id: user_id)
    return head :not_found if user.blank?

    body     = params[:body].to_s
    files    = Array(params[:files]).compact_blank
    metadata = familiar_metadata(params)
    metadata[:in_reply_to] = params[:in_reply_to] if params[:in_reply_to].present?

    return head :bad_request if body.empty? && files.empty?

    state = (params[:state].presence || :delivered).to_sym
    state = :delivered unless Message.states.key?(state.to_s)

    conversation = familiar_resolve_conversation(user)

    message = conversation.messages.create!(
      user:         user,
      direction:    :inbound,
      state:        state,
      body:         body,
      metadata:     metadata,
      delivered_at: (state == :delivered ? Time.current : nil),
    )
    message.files.attach(files) if files.any?

    # NOTE: Familiar processing lives in familiar_update, not here — this endpoint
    # fires on the initial "..." streaming placeholder before the reply
    # exists. Processing here would flip the pet expression too early.
    familiar_broadcast(user, message)
    familiar_notify(user, message)

    render json: message.as_wire, status: :ok
  end

  def familiar_update
    return head :unauthorized unless familiar_authorized?

    message = Message.find_by(id: params[:id])
    return head :not_found if message.blank?

    if params.key?(:body)
      message.body = params[:body].to_s
    end

    if params[:state].present?
      new_state = params[:state].to_sym
      if Message.states.key?(new_state.to_s)
        message.state = new_state
        message.delivered_at = Time.current if new_state == :delivered && message.delivered_at.blank?
      end
    end

    if params[:metadata].present?
      # Merge, don't replace — other writers' fields must survive.
      incoming = familiar_metadata(params)
      message.metadata = (message.metadata || {}).merge(incoming.stringify_keys)
    end

    # Attached before the save so they go in with it. Attaching to a saved record with nothing
    # pending saves it again, and that second save would clear `saved_change_to_state?` below.
    if params[:files].present?
      message.files.attach(Array(params[:files]).compact_blank)
    end

    message.save!

    # Optional re-timestamp: Claude turns that spawned action-request cards
    # (permission / plan / question) get created BEFORE those cards, so
    # they sort above them in the thread. Bumping `created_at` on finalize
    # slots the response after everything that happened during the turn.
    if params[:touch_created_at].present?
      message.update_column(:created_at, Time.current)
    end

    # Familiar marker/mood/expression processing runs HERE (on finalize), not
    # in familiar_create — the initial familiar_create fires with body "..." from
    # the streaming placeholder, which would prematurely flip the pet to
    # :neutral before Familiar has even replied. Only fire when the message
    # settles to :delivered and belongs to a familiar conversation.
    if message.state == "delivered" && message.saved_change_to_state? && message.conversation&.familiar?
      familiar_process_reply(message.user, message.conversation, message)
    end

    # The pre-standup brief finished writing. It runs in its own claude thread
    # because only a claude thread reaches the Mac, but it is read in the
    # primary familiar one — settling to `delivered` is the only signal there is
    # that the session is done, since the row is created as "…" and updated as
    # it streams. Ignores anything that isn't that report; see #forward!.
    if message.state == "delivered" && message.saved_change_to_state?
      ::StandupPrep.forward!(message)
      # And the same for the pre-interview brief, which rides the same
      # mechanism for the same reason: the research happens in a claude thread
      # because that is the only one that reaches the Mac, and what comes back
      # is filed against the application and pushed as a link. Ignores
      # anything that is not that report; see #submit!.
      ::InterviewBrief.submit!(message)
    end

    # Detect Anthropic usage-cap errors coming back through the failed-
    # message path. Mac's error text includes "out of usage / resets X".
    # If we can parse a reset time, flip the user to sleeping and rewrite
    # the body to the friendly in-character sleeping reply so the user
    # sees "Byte is sleeping" instead of the raw error.
    if message.conversation&.familiar? && %w[failed delivered].include?(message.state)
      reset_at = ::Familiar::SleepGuard.parse_reset_time(message.body, default_tz: message.user.timezone)
      if reset_at
        ::Familiar::SleepGuard.sleep_until!(message.user, reset_at)
        message.update!(
          body:     ::Familiar::SleepGuard.sleeping_reply_body(message.user, message.conversation),
          state:    :delivered,
          metadata: (message.metadata || {}).merge("kind" => "familiar", "source" => "sleep_guard"),
        )
      end
    end

    familiar_broadcast(message.user, message)
    familiar_notify(message.user, message) if message.state == "delivered" && message.saved_change_to_state?

    render json: message.as_wire, status: :ok
  end

  # Mac (or any other originator) creates a conversation action-request. Persists
  # the ConversationAction record, creates the accompanying action-request message
  # in the target conversation, broadcasts it, and returns the wire form
  # so the caller can correlate its blocking wait with the request_id.
  def familiar_create_action
    return head :unauthorized unless familiar_authorized?

    user_id = params[:user_id].presence || User.me.id
    user    = User.find_by(id: user_id)
    return head :not_found if user.blank?

    convo = familiar_resolve_conversation(user)
    return head :not_found if convo.nil?

    incoming    = familiar_metadata(params)
    request_id  = params[:request_id].presence || SecureRandom.uuid
    kind        = normalized_action_kind(params[:kind])
    tool_name   = params[:tool_name].to_s.presence
    tool_input  = familiar_json_field(params[:tool_input]) || {}
    buttons     = familiar_json_field(params[:buttons]) || []
    # For AskUserQuestion, the hook forwards a structured `questions`
    # array so the client can render stacked sections (one per question).
    # Falls back to nil when the action is a plain permission/plan.
    questions   = familiar_json_field(params[:questions])
    multi       = ActiveModel::Type::Boolean.new.cast(params[:multi_select])
    expires_at  = parse_expiry(params[:expires_in], params[:expires_at])

    action = ConversationAction.create!(
      user:         user,
      conversation: convo,
      request_id:   request_id,
      kind:         kind,
      talent_name:  tool_name,
      talent_input: tool_input,
      buttons:      buttons,
      multi_select: !!multi,
      expires_at:   expires_at,
    )

    message = convo.messages.create!(
      user:         user,
      direction:    :inbound,
      state:        :delivered,
      body:         params[:body].to_s,
      metadata:     {
        kind:              :"action-request",
        action_request_id: request_id,
        action_kind:       kind.to_s,
        action_state:      :pending,
        talent_name:       tool_name,
        talent_input:      tool_input,
        buttons:           buttons,
        questions:         questions,
        multi_select:      !!multi,
        title:             params[:title].to_s.presence,
        subtitle:          params[:subtitle].to_s.presence,
        expires_at:        expires_at&.iso8601(3),
      }.compact.merge(incoming.symbolize_keys.except(:action_state)),
      delivered_at: Time.current,
    )
    action.update!(message_id: message.id)

    MonitorChannel.broadcast_to(user, {
      id:      :familiar,
      channel: :familiar,
      data:    { kind: :message, message: message.as_wire },
    })

    # Action requests (permission, plan, question) are TIME-SENSITIVE —
    # Claude is blocked waiting for the user's tap. If the user has
    # walked away from the Familiar app, push a notification so they know to come
    # back. familiar_notify itself checks presence and skips when the user
    # is currently in-app.
    familiar_notify(user, message)

    render json: {
      request_id: action.request_id,
      message_id: message.id,
      action:     action.as_wire,
    }, status: :created
  end

  # Mac → Rails conversation metadata update (e.g. cwd changed after cd,
  # claude_session_id changed after /adopt). Secret-auth like the other
  # Mac agent webhooks; performs a MERGE (not replace) so multi-writer keys
  # coexist.
  def familiar_update_conversation
    return head :unauthorized unless familiar_authorized?

    convo = Conversation.find_by(id: params[:id])
    return head :not_found if convo.nil?

    if params[:metadata].present?
      incoming = familiar_metadata(params).stringify_keys
      convo.update!(metadata: (convo.metadata || {}).merge(incoming))
    end

    if params[:name].present?
      convo.update!(name: params[:name].to_s.strip)
    end

    MonitorChannel.broadcast_to(convo.user, {
      id:      :familiar,
      channel: :familiar,
      data:    { kind: :conversation, event: :updated, conversation: convo.as_wire },
    })

    render json: convo.as_wire
  end

  # A Mac telling us which directories exist, so the new-conversation picker
  # has something to offer. Pushed on boot and hourly rather than pulled,
  # because the whole point of caching it is that the answer has to be there
  # when the Mac isn't.
  #
  # Each Mac names itself in its launchd job. One that doesn't is
  # the laptop, which is the only one that reported before there were two.
  def mac_workspaces
    return head :unauthorized unless familiar_authorized?

    machine = params[:machine].to_s.presence_in(Conversation.machines.keys) || :laptop
    paths   = MacWorkspaces.replace!(params[:paths], machine: machine)
    render json: { ok: true, count: paths.length }
  end

  # The Mini saying which Claude sessions are working on Portfolio, whenever
  # that changes and every two minutes while any are (~/code/Byte/claude_census.rb).
  def familiar_claude_sessions
    return head :unauthorized unless familiar_authorized?

    machine = params[:machine].to_s.presence_in(Conversation.machines.keys) || :mini
    sessions = params.permit(sessions: FeatureBuilder::SESSION_FIELDS)[:sessions].to_a.map(&:to_h)
    listed = FeatureBuilder.report_sessions!(machine: machine, sessions: sessions)
    render json: { ok: true, count: listed.length }
  end

  # What the Mini read off Amazon's order pages (~/code/Byte/amazon_reader.rb),
  # applied in a job of its own (AmazonReadResultWorker).
  def familiar_amazon_orders
    return head :unauthorized unless familiar_authorized?

    payload = JSON.parse(request.raw_post) rescue nil
    return head :bad_request unless payload.is_a?(Hash)

    AmazonReadResultWorker.perform_async(
      payload.slice("read_at", "orders", "error", "needs_person"),
    )
    render json: { ok: true }
  end

  # A build handed over by a Claude session on the Mini (`bin/feature-build`),
  # with the brief that session wrote. It speaks in the owner's primary familiar
  # thread, the same as one started from a feature request, or on the card of
  # the `/q` that handed it over (`from_build_id`).
  def familiar_create_build
    return head :unauthorized unless familiar_authorized?

    request_text = params[:request].to_s.strip
    return render json: { error: :"request is empty" }, status: :bad_request if request_text.empty?

    quick = FeatureBuild.kind_quick.find_by(id: params[:from_build_id]) if params[:from_build_id].present?
    user = quick&.user || User.me
    build = FeatureBuilder.launch!(
      user:         user,
      conversation: quick&.conversation || Conversation.for_self_initiated(user),
      request:      request_text,
      title:        params[:title],
      parent:       quick,
    )
    # In the same request, so no build can exist that its handoff doesn't know.
    Handoff.find_by(name: params[:handoff].to_s)&.update!(feature_build: build)
    render json: {
      ok:     true,
      id:     build.id,
      title:  build.title,
      status: build.status,
      page:   system_claude_url,
    }
  end

  # The Mini on a `/feature` build: up and running with its link, its PR, or
  # why it couldn't start (~/code/Byte/builder.rb).
  def familiar_update_build
    return head :unauthorized unless familiar_authorized?

    build = FeatureBuild.find_by(id: params[:id])
    return head :not_found if build.nil?

    fields = params.permit(*FeatureBuilder::MINI_FIELDS, choices: []).to_h
    FeatureBuilder.update_from_mini!(build, fields)
    render json: { ok: true, status: build.status }
  end

  # `bin/handoff` recording a handoff before it sends anything, so the work is
  # tracked even if the sending fails partway. Sending the same name again
  # updates it rather than making a second.
  def familiar_create_handoff
    return head :unauthorized unless familiar_authorized?

    handoff = Handoff.find_or_initialize_by(name: params[:name].to_s)
    handoff.assign_attributes(
      user:  handoff.user || User.me,
      title: params[:title].presence || params[:name],
      sha:   params[:sha],
      host:  params[:host],
      paths: Array(params[:paths]),
    )
    return render json: { error: handoff.errors.full_messages }, status: :bad_request unless handoff.save

    render json: { ok: true, id: handoff.id, name: handoff.name }
  end

  # Where a handoff got to, from whoever knows: `bin/handoff` naming the open
  # build it gave the work to (`build_id`), the Mini saying a message carrying
  # it never arrived (`error`), or the builder saying it has merged it into its
  # branch (`taken`, from `builder-pr took`).
  def familiar_update_handoff
    return head :unauthorized unless familiar_authorized?

    handoff = Handoff.find_by(name: params[:name])
    return head :not_found if handoff.nil?

    build = FeatureBuild.find_by(id: params[:build_id]) if params[:build_id].present?
    # The session taking it can be a later one carrying the build on, so it
    # fills in a missing build without replacing the one it was given to.
    handoff.feature_build = build if build && (params[:taken].blank? || handoff.feature_build.nil?)
    handoff.error = params[:error].presence if params.key?(:error)
    handoff.taken_at ||= Time.current if params[:taken].present?
    handoff.save!
    render json: { ok: true, **handoff.summary }
  end

  # The handoffs `names` lists, or every one not yet shipped: what
  # `bin/handoff --list` prints, and how it knows a laptop branch can go.
  def familiar_handoffs
    return head :unauthorized unless familiar_authorized?

    handoffs = Handoff.where(user: User.me).order(:created_at)
    names = Array(params[:names]).compact_blank
    handoffs = names.any? ? handoffs.where(name: names) : handoffs.where(shipped_at: nil)
    # Where Rails reaches the Mini, for a laptop away from the house's network
    # to send it a handoff the same way.
    render json: { handoffs: handoffs.map(&:summary), mini_url: MacAgent.base_url(:mini) }
  end

  # A Claude session on the Mini handing a spell change to the scribe
  # (`bin/spell-draft`), the way the familiar's change_spell talent does. The card lands in
  # the thread the session speaks in, and nothing changes until it's approved.
  def familiar_create_spell_draft
    return head :unauthorized unless familiar_authorized?

    request_text = params[:request].to_s.strip
    return render json: { error: :"request is empty" }, status: :bad_request if request_text.empty?

    build = FeatureBuild.find_by(id: params[:build_id]) if params[:build_id].present?
    user = build&.user || User.me
    draft = Scribe.hand_over!(
      user:          user,
      conversation:  build&.conversation || Conversation.for_self_initiated(user),
      request:       request_text,
      spell_words:   params[:spell],
      branch_schema: (branch_arcana_schema if build),
    )
    render json: {
      ok:       true,
      id:       draft.id,
      title:    draft.title,
      spell_id: draft.spell_id,
      url:      familiar_spell_draft_url(draft),
    }
  end

  # A Feature Builder session writing a production script (`builder-pr script`
  # on the Mini). It waits on the owner's approval like any other.
  def familiar_create_production_script
    return head :unauthorized unless familiar_authorized?

    build = FeatureBuild.find_by(id: params[:build_id])
    if (replaced = FeatureBuilder.replaced_script(build, params[:title].to_s))
      ProductionScripts.edit!(
        replaced,
        code:       params[:code].to_s,
        commit_sha: params[:commit_sha].presence,
        edited_by:  :mini,
      )
      FeatureBuilder.script_sent!(replaced, updated: true)
      return render json: production_script_json(replaced)
    end

    script = ProductionScripts.create!(
      user:          build&.user || User.me,
      feature_build: build,
      title:         params[:title].to_s,
      code:          params[:code].to_s,
      commit_sha:    params[:commit_sha].to_s,
      edited_by:     :mini,
    )
    FeatureBuilder.script_sent!(script)
    render json: production_script_json(script)
  rescue ActiveRecord::RecordInvalid => e
    render json: { ok: false, error: e.record.errors.full_messages.to_sentence }, status: :unprocessable_entity
  end

  def familiar_update_production_script
    return head :unauthorized unless familiar_authorized?

    script = ProductionScript.find_by(id: params[:id])
    return head :not_found if script.nil?

    ProductionScripts.edit!(
      script,
      code:       params[:code].to_s,
      title:      params[:title].presence,
      commit_sha: params[:commit_sha].presence,
      edited_by:  :mini,
    )
    FeatureBuilder.script_sent!(script, updated: true)
    render json: production_script_json(script)
  rescue ActiveRecord::RecordInvalid => e
    render json: { ok: false, error: e.record.errors.full_messages.to_sentence }, status: :unprocessable_entity
  end

  # GitHub, for the Feature Builder's PRs: comments and reviews go back to the
  # session that wrote the PR, and a merge or close ends it. Signed with the
  # secret in FeatureBuilder::SECRET_KEY, and nothing is read before that checks.
  def github
    body      = request.raw_post
    signature = request.headers["X-Hub-Signature-256"]
    return head :unauthorized unless FeatureBuilder.valid_signature?(body, signature)

    event   = request.headers["X-GitHub-Event"].to_s
    outcome = event == "ping" ? :pong : FeatureBuilder.github!(event, JSON.parse(body))
    render json: { ok: true, outcome: outcome }
  end

  # Read-only agenda lookup for the familiar. Accepts either a symbolic `range`
  # (today / tomorrow / weekend / week / upcoming) or a free-form `q`
  # (mirrors AgendaItem search syntax). Returns a compact text summary
  # that the LLM can drop straight into a reply — pre-formatted in the
  # user's timezone as 12h AM/PM so we don't rely on the model to do
  # timezone math (it gets it wrong).
  def familiar_agenda
    return head :unauthorized unless familiar_authorized?

    user = User.find_by(id: params[:user_id].presence || User.me.id)
    return head :not_found if user.blank?

    scope = AgendaItem.where(agenda_id: user.accessible_agendas.select(:id))
    label = familiar_agenda_scope(scope, user, params[:range], params[:q])
    return render json: { error: :"unknown range" }, status: :bad_request if label.nil?

    items = label[:scope].order(:start_at).limit(50)
    lines = items.map { |it| familiar_format_agenda_line(it, user) }
    body  = lines.empty? ? "no items in that range." : lines.join("\n")

    render json: { range: label[:name], count: items.length, body: body }
  end

  # What the Feature Builder waits on the owner for, for the Mini's dashboard (NeedsYou),
  # with the Claude plan's usage it draws beside it.
  def familiar_needs_you
    return head :unauthorized unless familiar_authorized?

    render json: {
      needs_you: NeedsYou.call(User.me),
      upcoming:  NeedsYou.upcoming(User.me),
      claude:    NeedsYou.claude(User.me),
    }
  end

  # For the laptop's git hook after a pull: the merge commits of `repo`
  # (owner/name) it's still waiting to have.
  def familiar_pulls
    return head :unauthorized unless familiar_authorized?

    shas = FeatureBuild.to_pull.where(repo: params[:repo].to_s).pluck(:merge_sha)
    render json: { shas: shas }
  end

  # The hook again, with the ones its checkout has now.
  def familiar_pulled
    return head :unauthorized unless familiar_authorized?

    builds = FeatureBuilder.pulled!(params[:repo].to_s, params[:shas])
    render json: { pulled: builds.map(&:id) }
  end

  # The mirror of familiar_create: a message FROM the person, injected from off-web
  # (the Mac `tell` CLI, a cron job, a spell's bash step). familiar_create posts as
  # the Mac; this posts as them and gets a real familiar turn back, exactly as if
  # they'd typed it in the PWA — same stash capture, same timer fast path, same
  # sleep queue, because it goes through the same MessageIntake.
  #
  # Targets their default familiar conversation unless `conversation_id` says
  # otherwise. Refuses any other conversation: a CLI has no business steering
  # a claude/bash thread on the Mac that spawned it.
  def familiar_say
    return head :unauthorized unless familiar_authorized?

    user = User.find_by(id: params[:user_id].presence || User.me.id)
    return head :not_found if user.blank?

    conversation = familiar_say_conversation(user)
    return render json: { error: :"no familiar conversation" }, status: :not_found if conversation.nil?
    return render json: { error: :"not a familiar conversation" }, status: :unprocessable_entity unless conversation.familiar?

    intake = MessageIntake.new(
      user:         user,
      conversation: conversation,
      body:         params[:body].to_s,
      metadata:     familiar_metadata(params).symbolize_keys.reverse_merge(source: :cli),
    )
    message = intake.call
    return render json: { error: :"empty body" }, status: :bad_request if message.nil?

    # `turn` tells the CLI whether a reply is on its way, so it waits for one only when there is.
    render json: message.as_wire.merge(turn: intake.turn?), status: :created
  end

  # GET /webhooks/familiar/replies/:id — what Familiar has said since message :id, for `tell
  # --wait` to show in the terminal. The turn's own reply is the row carrying `in_reply_to`;
  # rows with no `in_reply_to` come along too, because a fast path's answer (the timer it set)
  # and a card a turn posts beside its reply carry none. Another message's reply is left out.
  #
  # `answered` comes from the turn's reply whether or not it is readable: a turn that settles
  # on saying nothing hides its reply, and the wait is over all the same.
  def familiar_replies
    return head :unauthorized unless familiar_authorized?

    user  = User.find_by(id: params[:user_id].presence || User.me.id)
    asked = user&.messages&.find_by(id: params[:id])
    return head :not_found if asked.nil?

    after   = asked.conversation.messages.inbound.where("messages.id > ?", asked.id)
    reply   = after.where("messages.metadata ->> 'in_reply_to' = ?", asked.id.to_s)
    replies = after.not_hidden.not_silent.where(
      "messages.metadata ->> 'in_reply_to' IS NULL OR messages.metadata ->> 'in_reply_to' = ?",
      asked.id.to_s,
    )

    # Answered is read before the replies, so a reply settling between the two queries is
    # always in the list as settled rather than ending the wait unseen.
    answered = reply.exists?(state: Message::SETTLED_STATES)
    render json: {
      message:  asked.as_wire,
      replies:  replies.order(:id).limit(20).map(&:as_wire),
      answered: answered,
    }
  end

  # POST /webhooks/familiar/job_mail — job mail the Mac watcher found, handed over
  # as a VERDICT rather than as a finished message.
  #
  # The watcher reads the personal Gmail, where the replies from actual people
  # arrive: the recruiter naming a time, the coordinator confirming it. What it
  # cannot know is whether the company is already on the board — that lives
  # here. So it sends what it decided and the card it would have posted, and
  # Familiar::JobMailOffer picks between speaking an offer and posting the card.
  #
  # Before this, the watcher posted the card itself through /webhooks/familiar and
  # there was no offer on that side at all; every beat it announced got typed
  # onto the board by hand a few minutes later.
  def familiar_job_mail
    return head :unauthorized unless familiar_authorized?

    user = User.find_by(id: params[:user_id].presence || User.me.id)
    return head :not_found if user.blank?
    return head :bad_request if params[:card].to_s.strip.empty?

    verdict     = {
      kind:     params[:kind].presence,
      company:  params[:company].presence,
      headline: params[:headline].presence,
    }
    occurred_at = Time.zone.parse(params[:occurred_at].to_s)
    outgoing    = params[:outgoing].present?

    # The mail itself, kept the way domain mail is. Nil when the watcher sent no
    # raw copy or it was too big to be worth one, and everything below carries
    # on without it — an email row makes the beat referable, it is not what
    # makes it worth announcing.
    email = Emails::StoreRaw.call(
      user:        user,
      raw:         decoded_mail(params[:raw_b64]),
      direction:   outgoing ? :outbound : :inbound,
      occurred_at: occurred_at,
      triage:      verdict.compact.merge(job: true, at: Time.current.iso8601),
    )

    message = Familiar::JobMailOffer.call(
      user:        user,
      verdict:     verdict,
      card:        params[:card].to_s,
      metadata:    familiar_metadata(params).symbolize_keys.reverse_merge(
        kind: :system, self_initiated: true, source: :job_mail_watcher,
      ),
      occurred_at: occurred_at,
      email:       email,
      body:        params[:body].presence,
      outgoing:    outgoing,
    )
    return render json: { error: :"no familiar conversation" }, status: :not_found if message.nil?
    # A reminder is filed on the row and says nothing, so there is no message.
    return render json: { filed: :reminder, job_note_id: message.id }, status: :created if message.is_a?(JobNote)

    render json: message.as_wire, status: :created
  end

  # POST /webhooks/familiar/mail — something done to a mail in Mail.app that only
  # the Mac can see, such as a flag. The mail is kept the way job mail is, so
  # there is an Email row to link to, and `mail` is invoked with
  # `action:` set to the event. Rails decides nothing further: what a flag
  # turns into belongs to whichever spell is attuned to `mail:action::flagged`.
  def familiar_mail
    return head :unauthorized unless familiar_authorized?

    user = User.find_by(id: params[:user_id].presence || User.me.id)
    return head :not_found if user.blank?
    return head :bad_request if params[:event].blank?

    email = Emails::StoreRaw.call(user: user, raw: decoded_mail(params[:raw_b64]))
    return render json: { error: :"mail not stored" }, status: :unprocessable_entity if email.nil?

    ::Arcana.invoke(user, :mail, {
      action:  params[:event].to_s.to_sym,
      id:      email.id,
      # A spell naming something after the subject would otherwise name it "".
      subject: email.subject.presence || "(no subject)",
      from:    email.from_display,
      url:     Rails.application.routes.url_helpers.email_url(id: email.id),
    })

    render json: { email_id: email.id }, status: :created
  end

  # The raw message, base64 on the wire. A mail body is only ASCII by
  # convention — an 8-bit Latin-1 part is legal and turns up — and JSON.generate
  # raises outright on a string that isn't valid UTF-8, which would lose the
  # whole announcement over an accented name in a signature.
  def decoded_mail(encoded)
    return nil if encoded.blank?

    Base64.decode64(encoded.to_s).presence
  end

  # POST /webhooks/familiar/photo — a picture from the house, straight into the
  # familiar thread. The doorbell camera when the bell goes; a snapshot off any of
  # the others.
  #
  # Home Assistant posts the JPEG ITSELF rather than handing over a URL for us
  # to turn around and fetch. One request instead of three, nothing about the
  # camera has to be reachable from outside the house, and the picture is the
  # frame from the moment the bell rang rather than whatever the camera happens
  # to be looking at by the time we get round to asking.
  #
  # Deliberately not a model turn. There is nothing to reason about — they want
  # to see who is at the door, and a GPT call sitting between the bell and the
  # picture would cost seconds to add nothing.
  def familiar_photo
    user = familiar_photo_user
    return head :unauthorized if user.nil?

    conversation = familiar_say_conversation(user)
    return render json: { error: :"no familiar conversation" }, status: :not_found if conversation.nil?
    return render json: { error: :"not a familiar conversation" }, status: :unprocessable_entity unless conversation.familiar?

    images = ImageIntake.call(params[:files])
    return render json: { error: images.error }, status: :unprocessable_entity unless images.ok?

    meta = familiar_metadata(params).symbolize_keys

    # `source` means two different things on either side of this door. The frame
    # shape uses it for live-vs-recording; a message uses it for provenance — photo,
    # cli, watch — and DailyAudit queries that vocabulary directly, as does
    # the client (api.js). A frame arrives carrying both senses at once, so the
    # camera's is moved under its own key. Keyed off `camera` rather than off the
    # value, so a caller labelling provenance by hand (`source: "hass"`, no
    # camera) is left exactly as it was.
    meta[:frame_source] = meta.delete(:source) if meta[:camera].present? && meta.key?(:source)

    # A caption is optional — an image on its own is a real message here, same
    # as it is from the composer. The frame shape carries `note`, a sentence
    # already written for a person ("Frame from 12:03:21 PM on Aug 24 (person
    # event)."), and it knows things this side cannot see: whether the frame is
    # live or pulled from a recording, and how far off the requested moment it
    # landed. Preferring it to the generic fallback means a ring arrives saying
    # what it is rather than "📷 New photo".
    caption = params[:body].to_s.strip.presence || meta[:note].to_s.strip
    message = ::Familiar::CompanionDelivery.deliver_plain(
      user:         user,
      conversation: conversation,
      text:         caption,
      files:        images.blobs,
      metadata:     meta.reverse_merge(kind: :familiar, source: :photo),
      push_title:   caption.presence || "📷 New photo",
    )

    # A doorbell ring goes to the housemate the automation names as well.
    # Shared rather than re-posted, so both people are looking at the same row:
    # one frame, one set of reactions, nothing to keep in step.
    share_doorbell!(message, user, params)

    render json: message.as_wire, status: :created
  end

  # The HASS doorbell payload as it really arrives (log_tracker 4589106):
  # `location: "doorbell"` with `rang: true`, alongside `type: "rang"`.
  #
  # Checked rather than assumed from the camera name, because the same camera
  # also reports a person merely SEEN — `subject`/`detected`, no ring — and
  # those are different events. That distinction is one somebody spent two
  # messages drawing in prod (3743/3746), and waking the house for a person
  # walking past the door is exactly the ping that got rejected there.
  # Three vocabularies say "somebody rang", and which one arrives depends on
  # who built the payload. The sensor calls it `type: "rang"` off
  # `binary_sensor.doorbell_visitor`; the automation sets `rang: true`; the frame
  # shape calls it `event: "doorbell"`. All three are the same fact, and a ring
  # that only carried the third would otherwise read as an ordinary photo and
  # never reach the housemate it was meant for.
  #
  # The location check still gates it, so a PERSON seen at the door — same
  # camera, `event: "person"` — stays what it is.
  def doorbell_ring?(meta)
    return false unless meta[:location].to_s.casecmp?("doorbell")

    meta[:rang].to_s == "true" ||
      meta[:type].to_s.casecmp?("rang") ||
      meta[:event].to_s.casecmp?("doorbell")
  end

  # Who a doorbell ring reaches besides whoever posted it.
  #
  # A literal id, by decision: there is no partner/spouse relation on User to
  # derive the other person from, and the alternative was making every automation that
  # posts a frame carry a name. If this ever points at someone who has left the
  # house, the ring quietly goes to the wrong pocket and nothing here will say
  # so — that is the cost being accepted, and it's why the lookup below tolerates
  # the row being gone rather than raising inside a webhook.
  DOORBELL_SHARE_USER_ID = 58_128 # Alchemibluum (Chelsea)

  def share_doorbell!(message, user, params)
    meta = familiar_metadata(params).with_indifferent_access
    return unless doorbell_ring?(meta)

    recipient = User.find_by(id: DOORBELL_SHARE_USER_ID)
    # Nothing to do when she's the one it was posted for: the frame is already
    # in her thread, and a share would show it to her twice.
    return if recipient.nil? || recipient.id == user.id

    MessageShare.share_with!(message, to: recipient)
  end

  # Who the picture is for, and the only thing standing between the outside
  # world and somebody's thread. Two doors, because two kinds of caller need
  # this one.
  #
  # The Mac bridge holds the shared secret and speaks FOR whoever it names, so
  # `user_id` is its to pass — that's the existing contract every other
  # `webhooks/familiar/*` action runs on. An API key is not a bearer of authority
  # over the house, it IS a person: whoever holds it gets their own thread and
  # `user_id` is ignored, because a key that could name somebody else is a key
  # that can put a photo of a stranger's front door into their pocket.
  #
  # Header auth only, deliberately. This controller skips CSRF verification, so
  # honoring a session cookie here would mean any page anybody happens to visit
  # could post into their familiar thread. `current_user` only reads headers when
  # `HTTP_AUTHORIZATION` is present (see AuthHelper), and the blank check is what
  # keeps it that way rather than trusting that to stay true.
  def familiar_photo_user
    return User.find_by(id: params[:user_id].presence || User.me.id) if familiar_authorized?
    return nil if request.headers["HTTP_AUTHORIZATION"].blank?

    user = current_user
    return nil if user.nil? || user.guest?

    user
  end

  # Explicit id wins; otherwise their most recent familiar thread, falling back to
  # the default. `Conversation.default_for` can hand back a claude thread
  # for the owner, which is not what "send this to the familiar" means.
  def familiar_say_conversation(user)
    id = params[:conversation_id].presence
    return user.conversations.find_by(id: id) if id

    # `ordered` rather than a bare last_message_at DESC: Postgres sorts NULLs
    # FIRST on a descending order, so a familiar thread that was created and never
    # used would quietly capture every message sent this way. The wall tablet
    # captures it for the same reason and is excluded for the same reason.
    Conversation.for_self_initiated(user) || Conversation.default_for(user)
  end

  # Weather passthrough for the familiar — server holds WEATHER_APIKEY.
  # No location param support yet: uses the home coords the dashboard
  # already uses. Returns a compact one-liner suitable for chat.
  def familiar_weather
    return head :unauthorized unless familiar_authorized?

    body = WeatherService.summary
    return render json: { error: :"weather unavailable" }, status: :service_unavailable if body.blank?

    render json: { body: body }
  end

  def push_notification_subscribe
    version = request.headers["IncantationPushVersion"].presence
    Rails.logger.info("Received subscription request! [#{current_user&.username}] (#{version.inspect})")
    return head :ok unless version.to_s == "2"

    # return head :ok unless request.headers["UserJWT"].present?
    # user = jwt_user(request.headers["UserJWT"])
    Rails.logger.info("Sub version 2! #{current_user&.username}")
    return head :ok if !user_signed_in? || current_user.guest?
    # This browser is the admin's, so it signs up for nobody else's alerts.
    return head :ok if impersonating?

    Rails.logger.info("Signed in!")
    keys = push_subscription_keys
    channel   = params[:channel].presence || :speak
    endpoint  = params[:endpoint].to_s
    device_id = params[:device_id].to_s.presence

    # Nothing can be sent to a subscription with no endpoint, and a blank one
    # would match the next blank one and be overwritten by it.
    return render json: { errors: ["endpoint required"] }, status: :bad_request if endpoint.blank?

    # One row per DEVICE. The endpoint is NOT the device — it's the device's
    # current address, and iOS issues a new one every time it revokes a
    # subscription, which it does whenever a push arrives that shows no
    # notification. Keyed on the endpoint alone, every revocation filed a brand
    # new device: 21 live rows for one person across three actual devices, of
    # which two were real and nineteen were addresses nothing listens to. The
    # fan-out is serial, so those nineteen were nineteen timeouts standing in
    # front of the phone that mattered.
    #
    # `device_id` is generated by the client and kept in localStorage, so the
    # same install keeps one row and its endpoint is rewritten in place. A
    # client that doesn't send one (an older bundle, a cleared localStorage)
    # falls back to matching on the endpoint, which is what this did before and
    # is still right for a device whose address hasn't moved.
    scope    = current_user.push_subs.for_channel(channel)
    push_sub = (device_id.present? ? scope.find_by(device_id: device_id) : nil)
    push_sub ||= scope.find_by(endpoint: endpoint)
    push_sub ||= current_user.push_subs.new(channel: channel)
    # The same install arriving with a different address means the old one was
    # revoked. Counted, so how often that happens to each device can be read.
    push_sub.endpoint_changes += 1 if push_sub.persisted? && push_sub.endpoint != endpoint
    push_sub.assign_attributes({
      endpoint:      endpoint,
      device_id:     device_id || push_sub.device_id,
      registered_at: Time.current,
      retired_at:    nil,
      **keys,
    })
    Rails.logger.info("Initialized!")

    if push_sub.save
      # An endpoint is one browser, signed in as one person at a time. Signed
      # in as someone else earlier, it would otherwise keep getting their
      # notifications alongside its own.
      taken = UserPushSubscription.where(endpoint: endpoint).where.not(user_id: current_user.id)
      taken.find_each { |sub| sub.update!(registered_at: nil, retired_at: Time.current) }
      remember_browser_push_sub(push_sub)
      Rails.logger.info("Saved!")
      head :ok
    else
      Rails.logger.warn("\e[31mERROR:\e[0m #{push_sub.errors.full_messages}")
      render json: { errors: push_sub.errors.full_messages }, status: :bad_request
    end
  end

  def push_notification_unsubscribe
    return head :ok if !user_signed_in? || impersonating?

    channel   = params[:channel].presence || :speak
    endpoint  = params[:endpoint].to_s
    device_id = params[:device_id].to_s.presence

    # Turning notifications off is a decision about THIS device. Scoped by
    # channel alone it retired whichever row happened to come back first, so
    # tapping the bell off on the phone could silence the desktop instead.
    scope    = current_user.push_subs.for_channel(channel)
    push_sub = (device_id.present? ? scope.find_by(device_id: device_id) : nil)
    push_sub ||= (endpoint.present? ? scope.find_by(endpoint: endpoint) : nil)

    if push_sub
      push_sub.update(registered_at: nil)
      Rails.logger.info("[WEBPUSH] Unsubscribed #{current_user.username} from #{channel}")
    end

    head :ok
  end

  def push_diagnostic
    user = current_user&.username || "anonymous"
    event = params[:event]
    permission = params[:permission]
    opted_out = params[:optedOut]
    error = params[:error]
    timestamp = params[:timestamp]

    Rails.logger.error("[PUSH_DIAG] #{user} | #{event} | permission=#{permission} | optedOut=#{opted_out} | error=#{error} | #{timestamp}")
    head :ok
  end

  private

  # `PushSubscription#toJSON` nests the keys, and most of the PWAs post that
  # shape straight through. The Timers PWA builds its body by hand and sends
  # them flat, which raised NoMethodError on nil here and 500'd every attempt —
  # which is why the timers channel has never had a single subscription row.
  def push_subscription_keys
    nested = params.permit(keys: [:auth, :p256dh])[:keys]
    return nested.slice(:auth, :p256dh).to_h.symbolize_keys if nested.present?

    params.permit(:auth, :p256dh).to_h.symbolize_keys
  end

  # Familiar replies no longer arrive through this controller — they are built,
  # streamed, and finalized in-process by Familiar::Oracle::Turn, which owns talent
  # dispatch, proposal building, and expression settling.
  #
  # This remains only as a safety net for a familiar-conversation message that
  # somehow lands via the Mac webhook (a stale Mac process still holding a
  # message id from before the cutover). It settles the pet so the thinking
  # overlay can't stick, and says so loudly in the log.
  def familiar_process_reply(_user, _conversation, message)
    conversation = message.conversation
    Rails.logger.warn(
      "[Familiar] reply arrived via the Mac webhook for conversation=#{conversation.id} " \
      "message=#{message.id}. Familiar runs in Rails now; this path should be dead.",
    )
    Familiar::ExpressionState.settle!(conversation)
  rescue StandardError => e
    Rails.logger.warn("[Familiar] reply-processing failed: #{e.class}: #{e.message}")
    # Even on error, don't leave the pet frozen thinking forever.
    Familiar::ExpressionState.settle!(message.conversation) rescue nil
  end

  def normalized_action_kind(raw)
    sym = raw.to_s.downcase.to_sym
    ConversationAction.kinds.key?(sym.to_s) ? sym : :permission
  end

  def familiar_json_field(raw)
    return raw if raw.is_a?(Array) || raw.is_a?(Hash)
    return raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)

    JSON.parse(raw.to_s) rescue nil
  end

  def parse_expiry(expires_in, expires_at)
    if expires_at.present?
      Time.zone.parse(expires_at.to_s) rescue nil
    elsif expires_in.present?
      expires_in.to_i.seconds.from_now
    end
  end

  def familiar_agenda_scope(base, user, range, query)
    q = query.to_s.strip
    return { name: q, scope: AgendaItem.query(q).where(id: base.select(:id)) } if q.present?

    now       = Time.current
    tz        = user.timezone
    zone_now  = now.in_time_zone(tz)
    case range.to_s.downcase.presence || "upcoming"
    when "today"
      { name: :today, scope: base.where(start_at: zone_now.all_day) }
    when "tomorrow"
      day = zone_now.tomorrow
      { name: :tomorrow, scope: base.where(start_at: day.all_day) }
    when "weekend"
      # This coming Sat/Sun in the user's TZ. If today is Sat, "weekend"
      # means today + tomorrow; if Sun, just today.
      sat   = zone_now.next_occurring(:saturday)
      sat   = zone_now.beginning_of_day if [6, 0].include?(zone_now.wday)
      sun   = sat + 1.day
      start = [zone_now, sat.beginning_of_day].max
      finish = sun.end_of_day
      { name: :weekend, scope: base.where(start_at: start..finish) }
    when "week"
      finish = (zone_now + 7.days).end_of_day
      { name: :week, scope: base.where(start_at: zone_now..finish) }
    when "upcoming"
      { name: :upcoming, scope: base.upcoming.where(start_at: ...(zone_now + 14.days)) }
    end
  end

  def familiar_format_agenda_line(item, user)
    tz = user.timezone
    start = item.start_at&.in_time_zone(tz)
    return "- #{item.name} (no time)" if start.nil?

    stamp = start.strftime("%a %-m/%-d %-I:%M %p")
    parts = ["#{stamp}  #{item.name}"]
    parts << "@ #{item.location}" if item.location.present?
    "- #{parts.join("  ")}"
  end

  def production_script_json(script)
    {
      ok:     true,
      id:     script.id,
      status: script.status,
      url:    system_production_script_url(script),
    }
  end

  # The build branch's schema.txt that `bin/spell-draft` sends along, kept only
  # when it differs from the deployed one: that's when the spell can use
  # something the branch adds.
  def branch_arcana_schema
    text = params[:schema].to_s
    return nil if text.strip.empty?
    return nil if text == File.read(Arcana::Validator.schema_path)

    text
  end

  def familiar_authorized?
    MacAgent.valid_secret?(request.headers["X-Mac-Agent-Secret"])
  end

  # Prefer an explicit conversation_id (Mac echoes back what we passed
  # forward). If absent, look up an in_reply_to → find that message's
  # conversation. Absolute fallback: the user's default conversation.
  # Which thread a reply from the Mac belongs to.
  #
  # Both hints are the Mac's, and both can be wrong at once: a daily audit
  # naming a companion conversation with an `in_reply_to` pointing at a device
  # command from weeks earlier in a third thread, when the audit itself had been
  # posted somewhere else entirely. The explicit id wins, so a full engineering
  # report gets published inside a companion thread as a `claude` message with
  # no prompt above it.
  #
  # So a hint is now checked rather than obeyed. Nothing reaching this
  # controller is ever a familiar turn — the in-Rails turn does not route through
  # these webhooks at all (see the MessageNotifier note below) — so a hint naming a
  # companion thread is not a bad guess but an impossible answer, and the one
  # thing we can rule out without knowing anything else about the message. Only
  # the hints are held to that; where an unrouted message goes is the fallback's
  # question, and the answer there is the person's primary thread whether or not
  # it happens to be a companion.
  def familiar_resolve_conversation(user)
    familiar_routable(user.conversations.find_by(id: params[:conversation_id].presence)) ||
      familiar_routable(familiar_reply_parent(user)&.conversation) ||
      familiar_fallback_conversation(user)
  end

  # How old the message being answered may be. A reply is an answer to something
  # just said; past this it is the Mac replaying state, not a conversation.
  #
  # Mis-routed reports name one: a "turn the fan to high" and a thank-you from
  # weeks earlier, long dead and in a thread neither report had anything to do
  # with.
  REPLY_MAX_AGE = 6.hours

  def familiar_reply_parent(user)
    reply_id = params[:in_reply_to].presence
    parent   = reply_id && user.messages.find_by(id: reply_id)
    return nil if parent.nil? || parent.created_at < REPLY_MAX_AGE.ago

    parent
  end

  # A thread this controller is allowed to write into. Companion threads belong
  # to the familiar and reach it by another path entirely.
  def familiar_routable(conversation)
    return nil if conversation.nil? || conversation.familiar?

    conversation
  end

  # Where a message goes when neither hint survived: the PRIMARY thread, the one
  # the account has actually settled on (Conversation.primary_for). It is a
  # decision rather than a race, which is the whole property wanted here —
  # Conversation.default_for is "whichever thread was active most recently",
  # a moving target and the reason a stray message can land anywhere at all.
  #
  # Matching by name was the first attempt and it silently stopped matching: the
  # main thread is `Byte`, and Byte is a companion, so a scope excluding familiar
  # mode ruled out the very thread it was looking for and every `byte "..."` from
  # the CLI fell through to `.first` — the newest thread of any kind. That is how
  # a "alert" test message ended up in a Claude thread named Memory.
  #
  # The primary thread being a companion is not the same thing as a hint naming
  # one: `familiar_routable` still refuses to be STEERED into a companion by the Mac,
  # so a mis-addressed reply lands here, in the person's own main thread, rather
  # than in whichever pet the Mac happened to name.
  FALLBACK_NAME = "Byte".freeze

  def familiar_fallback_conversation(user)
    Conversation.primary_for(user) || familiar_named_conversation(user)
  end

  # No companion thread at all on the account — an unusual shape, but the one the
  # webhook can still be reached in, so it keeps the old answer.
  def familiar_named_conversation(user)
    scope = user.conversations.active.real.ordered.where.not(mode: :familiar)
    scope.find_by(name: FALLBACK_NAME) || scope.first || Conversation.default_for(user)
  end

  def familiar_metadata(params)
    raw = params[:metadata]
    return {} if raw.blank?
    return raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
    return raw if raw.is_a?(Hash)

    JSON.parse(raw.to_s) rescue {}
  end

  def familiar_broadcast(user, message)
    MonitorChannel.broadcast_to(user, {
      id:      :familiar,
      channel: :familiar,
      data:    { kind: :message, message: message.as_wire },
    })
  end

  # Extracted to MessageNotifier so the in-Rails familiar turn — which never routes
  # through this controller — pushes with identical framing and presence rules.
  def familiar_notify(user, message)
    MessageNotifier.notify(user, message)
  end

  # The attunement grammar, read backwards: `garage:direction:open` is the
  # invocation a spell attuned to `garage:direction:open` would want.
  #
  # It exists because a Shortcut has no other way to say it. The invoke
  # shortcut hands over exactly one string, and until now that whole string
  # became the scope — so `garage:direction:open` invoked a scope literally
  # named "garage:direction:open" and matched nothing, silently, with a 200
  # back. Anything with a payload had to go through the dictionary branch and
  # know the scope twice, once in the path and once in the body.
  #
  #   garage                      -> "garage",       {}
  #   garage:direction:open       -> "garage",       { "direction" => "open" }
  #   garage direction:open       -> "garage",       { "direction" => "open" }
  #   watch-action a:b:c d:e      -> "watch-action", { "a" => { "b" => "c" }, "d" => "e" }
  #
  # A scope with no colons parses to itself and an empty payload, which is what
  # every current caller sends — including the path form, where `scope` comes
  # off the URL and can't contain a colon in the first place.
  # The same event arriving again, rather than a second one.
  #
  # Home Assistant's `rest_command` gives up around ten seconds and re-sends,
  # and the work behind an invocation runs INLINE in this request - five spells
  # for a single button press, which can take eleven seconds. The retry then
  # goes all the way through: two `action_events` sharing a timestamp to the
  # microsecond, and two attribution cards for one event.
  #
  # A payload that carries `pressed_at` has said when the thing happened, so
  # the press has an identity and two deliveries of it are one press. Payloads
  # without one are not deduped - there is nothing to key on, and guessing at
  # an identity from the whole body would swallow a second genuine event that
  # happened to look the same.
  #
  # `unless_exist` is SET NX on Redis, so the claim is atomic and two requests
  # in flight together cannot both take it.
  def replayed_invocation?(scope, data)
    return false unless data.is_a?(Hash)

    stamp = data[:pressed_at].presence
    return false if stamp.blank?

    key = ["arcana_invocation", scope, data[:device_id], data[:type], stamp].join(":")
    !Rails.cache.write(key, true, expires_in: INVOKE_REPLAY_WINDOW, unless_exist: true)
  end

  def json_params
    return @json_params if defined?(@json_params)

    json = params.to_unsafe_h.except(:controller, :action, :json).reverse_merge(unlabeled_json_body)
    return (@json_params = json) unless json.keys.length == 2 # uuid and broken json

    json_key = json.except(:uuid).keys.first
    return (@json_params = json) unless json[json_key].nil?

    @json_params = json.except(json_key).merge(JSON.parse(json_key, symbolize_names: true))
  rescue JSON::ParserError
    @json_params = json
  end

  # Rails only parses a body labeled as JSON. A Shortcut sending its body as a
  # File labels it text/plain. Newer iOS sends any body in a form nginx refuses
  # outright, so the same JSON can instead ride a GET as the `json` query param.
  def unlabeled_json_body
    raw = params[:json].presence
    raw ||= request.raw_post if request.media_type.blank? || request.media_type == "text/plain"
    return {} if raw.blank?

    body = JSON.parse(raw.to_s)
    body.is_a?(::Hash) ? body : {}
  rescue JSON::ParserError
    {}
  end

  # What a webhook spell reads. `body` is the request exactly as sent, because a
  # signature is over those bytes and re-serialized params never match them.
  # Credentials stay out of `headers`.
  def webhook_data
    headers = request.headers.env.filter_map { |key, value|
      next unless key.start_with?("HTTP_")
      next if key.in?(["HTTP_AUTHORIZATION", "HTTP_COOKIE"])

      [key.delete_prefix("HTTP_").downcase.tr("_", "-"), value]
    }.to_h
    { params: json_params, headers: headers, body: request.raw_post.to_s }
  end

  def none_unless_user
    head :no_content unless user_signed_in?
  end

  def none_unless_admin
    head :no_content unless user_signed_in? && current_user.admin?
  end

  def post_params
    ::Rails.logger.warn(params.permit!.to_h.to_s)
  end
end
