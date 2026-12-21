# Two weeks before an app's TestFlight build ends (AppDevices::BuildExpiry): a row on the Claude
# list, unless a newer build or a release has come since.
class BuildExpiryWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 3

  def perform(user_id, app, expires_at)
    user = User.find_by(id: user_id)
    return if user.nil?

    AppDevices::BuildExpiry.new(user, app).due!(expires_at)
  end
end
