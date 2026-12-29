module AuthHelper
  # Paths that render data rather than a page. Nothing here is somewhere a
  # person can be dropped after logging in.
  NON_PAGE_EXTENSIONS = /\.(json|js|csv|xml|pdf|png|jpe?g|gif|svg|ico|txt|webmanifest|map)\z/i
  # Secure only in production, where everything is https: specs and a local
  # server sign in over plain http. Host-only under test, whose client sends a
  # `domain=example.com` cookie to example.com alone, never www.example.com.
  REMEMBER_COOKIE = {
    domain:     (:all unless Rails.env.test?),
    tld_length: 2,
    httponly:   true,
    same_site:  :lax,
    secure:     Rails.env.production?,
  }.freeze

  def jwt
    return if !user_signed_in? || current_user.guest?

    payload = { user_id: current_user.id, exp: 24.hours.from_now.to_i }
    JWT.encode(payload, Rails.application.secret_key_base, "HS256")
  end

  def jwt_user(token)
    decoded = JWT.decode(token, Rails.application.secret_key_base, true, algorithm: "HS256")
    return unless decoded.is_a?(Array) && decoded.first.is_a?(Hash)

    decoded.first["user_id"].presence&.then { |id|
      @auth_type = :jwt
      @auth_type_id = id
      User.find(id)
    }
  end

  def guest_account?
    current_user&.guest?
  end

  def user_signed_in?
    current_user.present?
  end

  def show_guest_banner
    @show_guest_banner = true
  end

  def unauthorize_user
    redirect_to previous_url if current_user.present?
  end

  def previous_url(fallback=nil)
    navigable_path(session[:forwarding_url]) || fallback || lists_path
  end

  # Sessions minted before the filter below existed are still carrying data
  # URLs, and a redirect target should never be able to walk off the app.
  def navigable_path(path)
    return if path.blank?
    return unless path.start_with?("/") && !path.start_with?("//")
    return if path.split("?").first.match?(NON_PAGE_EXTENSIONS)

    path
  end

  # Only a real page navigation is somewhere worth coming back to. Background
  # fetches hit the same `authorize_user` filter that pages do, so without this
  # a PWA polling /chores/icons/signature or /agenda/sync/bootstrap while its
  # session lapsed leaves that URL as the post-login destination — and you log
  # in and land on raw JSON.
  def navigable_request?
    return false unless request.get?
    return false if request.xhr?

    # Browsers send Sec-Fetch-Dest on everything; only a top-level document
    # navigation says "document" (fetch and XHR say "empty", frames say
    # "iframe"). Non-browser clients omit it, so absence can't disqualify —
    # the format check below is what carries those.
    dest = request.headers["Sec-Fetch-Dest"]
    return false if dest.present? && dest != "document"

    request.format.html?
  end

  def controller_action
    "#{controller_path}##{action_name}"
  end

  def store_previous_url
    return unless navigable_request? # Only store page navigations
    return if controller_action == "users#account" # Don't store Account page
    # Don't store login pages, or the single-use QR/code pages either side of them
    return if controller_action.match?(%r{^users/(sessions|registrations|device_logins)})
    return if user_signed_in? && !guest_account? # Don't store if already logged in
    # A project's About page is where a page that needs signing in sends someone,
    # so it never takes the place of the page they were trying to open.
    return if controller_action == "playground#show" && session[:forwarding_url].present?

    session[:forwarding_url] = request.fullpath || request.original_url
  end

  def store_and_login(**msg)
    msg = { notice: "Please sign in before continuing." } if msg.blank?
    store_previous_url
    redirect_to login_path, **msg
  end

  # A guest account is for somebody who has ARRIVED — a page in front of them,
  # with things on it they can act on and nowhere to put the result. A data
  # endpoint reached carrying no session is not an arrival. It is a client whose
  # session lapsed, or one that keeps no session at all, and minting an account
  # for it hands the next write to an empty stranger instead of asking the
  # client to sign in again.
  #
  # `navigable_request?` already draws exactly this line, and its own comment
  # names two of the four endpoints that were doing the minting. One day's
  # crawl: 21,675 guest accounts, and the request that created each one was
  # `/chores/icons.json` 13,235 times, `/agenda/sync/bootstrap` 4,477,
  # `/agenda_preference` 1,421 — every one of them `Sec-Fetch-Dest: empty` or
  # `serviceworker` with `Accept: application/json`. TWO were a page.
  #
  # A real first visit is unaffected: the page navigation mints, and the fetches
  # it fires carry the session it was given. The shared-recipe and playground
  # links that this filter exists for are page navigations and always were.
  def authorize_user_or_guest
    return if current_user.present?
    return head(:unauthorized) unless navigable_request?

    store_previous_url
    create_guest_user

    flash.now[:notice] = "We've signed you up with a guest account!"
  end

  def authorize_user
    if current_user.nil?
      store_previous_url
      return if redirect_to_about_page

      redirect_to login_path, notice: "Please sign in before continuing."
    elsif current_user.guest?
      return if redirect_to_about_page

      redirect_to account_path, notice: "Please finish setting up your account before continuing."
    end
  end

  def authorize_admin
    if current_user.nil?
      store_previous_url
      return if redirect_to_about_page

      redirect_to login_path, notice: "Please sign in before continuing."
    elsif !current_user.admin?
      return if redirect_to_about_page

      redirect_to account_path, alert: "Sorry, you do not have access to this page."
    end
  end

  # A page visit turned away from a Playground project lands on that project's
  # About page, which explains what it is and what opening it takes, rather
  # than a login wall or a bare error. Returns whether it redirected; anything
  # that isn't a page visit, or isn't a project, is left to the caller.
  def redirect_to_about_page # rubocop:disable Naming/PredicateMethod
    return false unless navigable_request?

    project = PlaygroundProject.for_request(request)
    return false if project.nil?

    # About pages live on the main site, not on an app's own subdomain.
    on_app_subdomain = request.subdomain.present? && request.subdomain != "www"
    if on_app_subdomain
      redirect_to playground_project_url(project, subdomain: false), allow_other_host: true
    else
      redirect_to playground_project_path(project)
    end
    true
  end

  def current_user
    @current_user ||= (
      if request.headers["HTTP_AUTHORIZATION"].present?
        auth_from_headers
      else
        auth_from_session
      end
    )
  end

  def create_guest_user
    @user = User.create(role: :guest)

    @auth_type = :guest
    @auth_type_id = @user.id
    sign_in @user
  end

  # Signing out is the browser leaving that person, so the notifications it
  # signed up for on their behalf stop with it. Signing back in brings them
  # back: each page that sends them registers again when it loads.
  def sign_out
    retire_browser_push_subs!
    forget_app_device
    clear_session
  end

  def sign_in(user)
    retire_browser_push_subs!
    start_session(user)
  end

  # The subscriptions this browser registered in this session, so signing out
  # can find them: the server has nothing else that says which rows are this
  # browser's.
  def remember_browser_push_sub(push_sub)
    session[:push_sub_ids] = Array(session[:push_sub_ids]) | [push_sub.id]
  end

  def retire_browser_push_subs!
    ids = Array(session[:push_sub_ids]) + Array(session[:impersonator_push_sub_ids])
    return if ids.empty?

    UserPushSubscription.where(id: ids).find_each { |sub|
      sub.update!(registered_at: nil, retired_at: Time.current)
    }
  end

  def clear_session
    session.clear
    forget_user_id

    @current_user = nil
  end

  def start_session(user)
    # Regenerating the session on login clears everything, including the
    # post-login destination the login actions redirect to right after. Carry
    # it across the reset so `redirect_to previous_url` lands where the user was
    # headed instead of falling back to /lists.
    forwarding_url = session[:forwarding_url]
    clear_session
    session[:forwarding_url] = forwarding_url if forwarding_url.present?
    session[:current_user_id] = user.id
    remember_user_id(user.id)
    @current_user = user
  end

  def auth_from_headers
    raw_auth = request.headers["HTTP_AUTHORIZATION"]
    return if raw_auth.blank?

    # Had issues where some clients were mixing up bearer vs basic
    # Just made this work for whatever prefix
    type, auth_string = raw_auth.split(" ", 2)

    # A phone app's device token carries its own prefix, so a revoked one stops
    # here instead of being decoded as a base64 user:pass.
    if AppDevice.token?(auth_string)
      return AppDevice.authenticate(auth_string)&.tap { |device|
        @current_device = device
        @auth_type = :app_device
        @auth_type_id = device.id
      }&.user
    end

    # Try API key first -  Base64-decoding hex keys can produce false
    # colons, causing them to be misidentified as basic auth
    api_user = ApiKey.authenticate(auth_string)&.tap { |key|
      @auth_type = :api_key
      @auth_type_id = key.id
    }&.user
    return api_user if api_user

    basic_auth_string = Base64.decode64(auth_string.to_s)
    if basic_auth_string.include?(":")
      User.auth_from_basic(basic_auth_string)&.tap { |user|
        @auth_type = :userpass
        @auth_type_id = user.id
      }
    end
  rescue ActiveRecord::StatementInvalid
    ApiKey.authenticate(auth_string)&.tap { |key|
      @auth_type = :api_key
      @auth_type_id = key.id
    }&.user
  end

  # The cookie that keeps someone signed in after the browser drops its session.
  # SIGNED, so it says who signed in rather than whoever a client claims to be,
  # and across every subdomain like the session, so a browser holds one of
  # them, not one per host that can disagree with the session.
  #
  # It used to be written twice, signed and then plain, and the plain write
  # replaced the signed one: the browser held a bare user id, and a request
  # that brought `current_user_id=<any id>` and no session was that person.
  def remembered_user_id
    return if cookies.nil?

    cookies.signed[:current_user_id].presence
  end

  # An app stays signed in for as long as its device is, whatever became of the web view's own
  # session: the app shows kept copies of its pages, so nobody would see it had been signed out.
  def app_device_user_id
    return if cookies.nil?

    AppDevice.user_id_for(cookies.signed[:app_device_id])
  end

  def remember_app_device(device)
    cookies.permanent.signed[:app_device_id] = { value: device.id, **REMEMBER_COOKIE }
  end

  def forget_app_device
    return if cookies.nil?

    cookies.delete(:app_device_id)
    cookies.delete(:app_device_id, **REMEMBER_COOKIE.slice(:domain, :tld_length).compact)
  end

  def remember_user_id(id)
    return if cookies.nil?

    cookies.permanent.signed[:current_user_id] = { value: id, **REMEMBER_COOKIE }
  end

  # Both the shared cookie and any bare host-only one left from before.
  def forget_user_id
    return if cookies.nil?

    [:current_user_id, :user_id].each { |name|
      cookies.delete(name)
      cookies.delete(name, **REMEMBER_COOKIE.slice(:domain, :tld_length).compact)
    }
  end

  def auth_from_session
    current_user_id = (
      session[:current_user_id].presence || session[:user_id].presence || remembered_user_id ||
      app_device_user_id
    )
    return if current_user_id.blank?

    user = User.find_by(id: current_user_id)
    return sign_out if user.nil?

    session[:current_user_id] = user.id
    remember_user_id(user.id)
    user
  end

  def current_ip
    @current_ip ||= request.try(:remote_ip) || request.env["HTTP_X_REAL_IP"] || request.env["REMOTE_ADDR"]
  end
end
