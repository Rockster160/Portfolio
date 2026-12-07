class AppWidgetReloadWorker
  include Sidekiq::Worker

  sidekiq_options retry: 1, queue: :default

  def perform(user_id)
    user = User.find_by(id: user_id)
    return if user.nil?

    AppPush.reload_widgets(user)
    AppPush.list_badges(user)
  end
end
