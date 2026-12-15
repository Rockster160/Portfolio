module AuthHelpers
  def sign_in(user)
    # Use controller's session and cookies in controller specs
    session[:current_user_id] = user.id
    if respond_to?(:cookies) && cookies.respond_to?(:signed)
      cookies.signed[:current_user_id] = user.id
    elsif respond_to?(:cookies)
      cookies[:current_user_id] = user.id
    end
  end
end

RSpec.configure do |config|
  config.include AuthHelpers, type: :controller
end

# Request specs sign in through the real login form, so the session is the one the app builds.
# The password is always written first: User.me is memoized for the whole process, so its
# in-memory digest can disagree with the row a previous example's rollback left behind.
module RequestAuthHelpers
  PASSWORD = "password123".freeze

  def sign_in(user)
    user.update!(password: PASSWORD, password_confirmation: PASSWORD)
    post login_path, params: { user: { username: user.username, password: PASSWORD } }
  end
end

RSpec.configure do |config|
  config.include RequestAuthHelpers, type: :request
end
