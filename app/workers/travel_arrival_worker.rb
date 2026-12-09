class TravelArrivalWorker
  include Sidekiq::Worker

  sidekiq_options retry: false

  # A phone arrival that has waited out its grace, or been backed up sooner by
  # a second report from the spot or the car parking there. The token is the
  # arrival's own, so one that was dropped or replaced since does nothing.
  def perform(user_id, token)
    user = User.find_by(id: user_id)
    TravelResolver.confirm_arrival(user, token) if user
  end
end
