# Who a request is signed in as, for code that runs before a controller does,
# such as a route constraint. It reads exactly what AuthHelper#auth_from_session
# trusts: the session, then the signed cookie. A bare id in a cookie is
# whatever the client wrote there, and never says who anyone is.
module RequestUser
  module_function

  def for(request)
    session = request.session
    id = (
      session[:current_user_id].presence ||
      session[:user_id].presence ||
      request.cookie_jar.signed[:current_user_id].presence
    )
    User.find_by(id: id) if id.present?
  end
end
