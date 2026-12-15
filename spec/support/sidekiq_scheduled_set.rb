# Jobs run inline in specs, so nothing is ever in Sidekiq's scheduled set, and the real set
# lives in the development Redis: walking it is slow, and a sweep could delete a job there.
RSpec.configure do |config|
  config.before { allow(Sidekiq::ScheduledSet).to receive(:new).and_return([]) }
end
