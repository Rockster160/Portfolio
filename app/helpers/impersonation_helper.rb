module ImpersonationHelper
  # An admin looking at the site as somebody else ("become"). Pages show a bar
  # to get back, and nothing that belongs to the browser rather than the
  # account - its notifications - is signed up while it lasts.
  def impersonating?
    session[:impersonator_id].present?
  end

  def impersonator
    User.find_by(id: session[:impersonator_id]) if impersonating?
  end

  # Swaps who the session is without signing the browser out: the admin's own
  # notifications on this browser stay as they are, and come back to the
  # session with them when they stop.
  def start_impersonating(target)
    admin = impersonator || current_user
    kept = (impersonating? ? session[:impersonator_push_sub_ids] : session[:push_sub_ids])
    start_session(target)
    session[:impersonator_id] = admin.id
    session[:impersonator_push_sub_ids] = kept
  end

  def stop_impersonating
    admin = impersonator
    kept = session[:impersonator_push_sub_ids]
    start_session(admin)
    session[:push_sub_ids] = kept
    admin
  end
end
