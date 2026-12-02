# Be sure to restart your server when you modify this file.

Rails.application.config.session_store(
  :cookie_store,
  key:        "_Portfolio_session",
  domain:     :all,
  tld_length: 2,
  same_site:  :lax,
  # Rack never commits a secure session over plain http, so locally the
  # session would silently never persist, and Sidekiq's Delete forms (which keep
  # their CSRF token there) would all come back "Forbidden".
  secure:     !Rails.env.development?,
)
