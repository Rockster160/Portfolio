class ApplicationController < ActionController::Base
  include SerializeHelper, AuthHelper, ImpersonationHelper

  # Prevent CSRF attacks by raising an exception.
  # For APIs, you may want to use :null_session instead.
  protect_from_forgery with: :exception, if: -> {
    !current_user&.perma_safe?
  } # Hack- skip CSRF for trusted household members (User::PERMA_SAFE_IDS)
  helper_method :current_user, :user_signed_in?, :guest_account?, :impersonating?, :impersonator,
    :feature?, :viewing_app, :agenda_app?, :agenda_tablet?, :dark_mode_class, :follows_device_theme?

  # skip_before_action :pretty_logit # Defined by gem
  # before_action :pretty_logit, if: -> { user_signed_in? } # Only log for signed in users
  before_action :tracker, :see_current_user, :remember_agenda_app
  before_action :show_guest_banner, if: :guest_account?
  prepend_before_action :block_banned_ip

  around_action :use_timezone
  around_action :open_interaction, unless: -> { request.get? || request.head? }

  # A guest is still on the way to signing in, so where they were is kept for it.
  after_action { session.delete(:forwarding_url) if user_signed_in? && !guest_account? }

  rescue_from ::ActiveRecord::RecordNotFound, with: :rescue_login
  rescue_from ::ActionDispatch::Http::Parameters::ParseError, with: :rescue_bad_params

  if Rails.env.production?
    rescue_from ::ActionController::InvalidAuthenticityToken, with: :handle_stale_csrf
    rescue_from ::ActionController::UnknownHttpMethod, with: :under_rug
    rescue_from ::ActionDispatch::Http::MimeNegotiation::InvalidType, with: :under_rug
    rescue_from ::ActionController::ParameterMissing, with: :under_rug
  end

  private

  # The page's theme. An account that has picked Light or Dark gets it from the server; one that
  # hasn't, and anyone signed out, follows the device (`layouts/_device_theme`).
  def dark_mode_class
    return if @skip_dark_mode

    :"dark-mode" if @force_dark_mode || current_user&.dark_mode
  end

  def follows_device_theme?
    !@skip_dark_mode && !@force_dark_mode && current_user&.dark_mode.nil?
  end

  # A signed-out visitor holds what guests hold.
  def feature?(flag)
    return current_user.feature?(flag) if current_user

    raise ArgumentError, "Unknown feature flag: #{flag}" unless ::FeatureFlag.valid?(flag)

    ::FeatureFlag.guest_flags.include?(flag.to_s)
  end

  # Which of the phone apps the page is open in (AppDevice::APPS), nil in a browser.
  def viewing_app
    return @viewing_app if defined?(@viewing_app)

    @viewing_app = AppDevice.app_from_user_agent(request.user_agent)
  end

  # Inside the Agenda app, a page shows only what belongs to a calendar. On a wall tablet it's the
  # Android app, which signs in through the tablet's setup rather than as a phone app.
  #
  # The app's web view also remembers it in a cookie (`remember_agenda_app`): the service worker
  # fetches the pages it keeps with the web view's cookies but not the app's user agent, which
  # Android gives no way to set for it, and a page kept from such a fetch must still be the app's.
  def agenda_app?
    viewing_app == :agenda || agenda_tablet? || cookies[:agenda_app].present?
  end

  def agenda_tablet? = request.user_agent.to_s.include?("ArcanaAgenda/")

  def remember_agenda_app
    return if cookies[:agenda_app].present?
    return unless viewing_app == :agenda || agenda_tablet?

    cookies.permanent[:agenda_app] = { value: "1", httponly: true, same_site: :lax }
  end

  # Refuses the request outright, for an action that only exists behind a flag.
  def require_feature!(flag)
    return if feature?(flag)

    render json: { errors: ["Not available"] }, status: :forbidden
  end

  def invoke_scope(scope, data={})
    Arcana.invoke(current_user, scope, data, auth: arcana_auth_type, auth_id: arcana_auth_id)
  end

  def arcana_auth_type
    return @auth_type if @auth_type
    return :invoke if current_user.blank?

    current_user.guest? ? :guest : :userpass
  end

  def arcana_auth_id
    @auth_type_id || current_user&.id
  end

  def tracker
    return if params[:checker]
    return if Rails.env.test?

    ::TrackerLogger.log_request(request, current_user)
  end

  def see_current_user
    Rails.logger.silence {
      store_previous_url

      if user_signed_in?
        current_user.see!
        request.env["exception_notifier.exception_data"] = {
          current_user: current_user,
          params:       params,
        }
      end
    }
  end

  def current_ip_spamming?
    LogTracker.where(ip_address: current_ip).where(created_at: 30.seconds.ago...).count >= 5
  end

  def ip_whitelisted?
    current_user&.perma_safe? || BannedIp.where(ip: current_ip, whitelisted: true).any?
  end

  # A stale CSRF token (or a missing-record auth path) from a logged-in session
  # is a client refreshing its token, never an attack — an attacker can't
  # produce a valid session. So only an anonymous client that keeps failing
  # while spamming is bannable; a signed-in user never is, even behind a shared
  # home IP that trips the spam heuristic. That (not a per-client fix) is what
  # stops a stale-token heartbeat from banning the whole household.
  def bannable_spam?
    current_user.blank? && !own_page? && !ip_whitelisted? && current_ip_spamming?
  end

  # One of the site's own pages asked, which the browser says itself. A page kept open after its
  # sign-in lapsed sends plenty at once, all of it with an old token.
  def own_page? = request.headers["Sec-Fetch-Site"] == "same-origin"

  def ban_current_ip!
    BannedIp.find_or_create_by(ip: current_ip)
    SlackNotifier.notify("Banned: #{current_ip}")
  end

  def ban_spam_ip(exception)
    ban_current_ip! if bannable_spam?
    raise exception
  end

  # PWAs hold pages open for days; CSRF tokens rotate with the session
  # under them. The mutation queue already recovers on 422 by refetching
  # the csrf endpoint and retrying — but if we let the exception escape,
  # every stale-token POST also hits ExceptionNotifier and Slacks.
  # Render 422 cleanly so legit stale tokens stay silent; escalate only
  # when the same user keeps hitting it (i.e., client recovery is
  # actually broken, not just a one-off rotation).
  def handle_stale_csrf(exception)
    if bannable_spam?
      ban_current_ip!
      raise exception
    end

    notify_if_stuck(exception)

    respond_to do |format|
      format.json { render json: { error: "stale_csrf" }, status: :unprocessable_entity }
      format.any  { head :unprocessable_entity }
    end
  end

  # Count stale-CSRF hits per user across a short window. A normal
  # recovery is a single 422 → /<csrf endpoint> → success, so one hit.
  # If a real user logs 3+ within a minute, their client is not
  # recovering — surface to Slack (throttled to once per user per 10m
  # so we know without flooding).
  def notify_if_stuck(exception)
    user = current_user
    return if user.nil? || user.id == 1

    count_key = "csrf_stale_count:user:#{user.id}"
    alert_key = "csrf_stale_alerted:user:#{user.id}"
    count = Rails.cache.increment(count_key, 1, expires_in: 60.seconds, initial: 0) || 1
    return if count < 3
    return if Rails.cache.exist?(alert_key)

    Rails.cache.write(alert_key, true, expires_in: 10.minutes)
    SlackNotifier.notify(
      "`#{user.username}` is hitting stale CSRF repeatedly on " \
      "`#{request.method} #{request.path}` — client recovery isn't working " \
      "(exception: `#{exception.class}`).",
    )
  end

  def rescue_login
    store_and_login
  end

  def under_rug
    head :unauthorized
  end

  # A phone on mobile data shares its address with strangers, so one of them being banned doesn't
  # shut out an app that's signed in.
  def block_banned_ip
    return if current_user&.perma_safe? || app_device_user_id.present? || @auth_type == :app_device

    # Not a 401, which tells an app that it's been signed out.
    head :forbidden if BannedIp.where(ip: current_ip, whitelisted: false).any?
  end

  def rescue_bad_params
    render(
      json:   {
        error:  "The request params are in an unexpected format. Please try again with valid JSON.",
        params: request.body.read(1005).truncate(1000),
      },
      status: :unprocessable_entity,
    )
  end

  # Anything a signed-in person sends that can change something is one
  # interaction, so a dispel can find it. A request carrying an API key is a
  # machine (HASS, a script) and is background. Reading a page never opens one.
  def open_interaction(&)
    user = current_user
    return yield if user.nil? || user.guest?

    Interaction.open(user, source: interaction_source, &)
  end

  def interaction_source
    @auth_type.to_s == "api_key" ? :webhook : :app
  end

  def use_timezone
    Time.use_zone(current_user&.timezone || User.timezone) {
      yield if block_given?
    }
  end
end
