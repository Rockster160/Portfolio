# This file is copied to spec/ when you run 'rails generate rspec:install'
require "spec_helper"
ENV["RAILS_ENV"] ||= "test"
require File.expand_path("../config/environment", __dir__)
# Prevent database truncation if the environment is production
abort("The Rails environment is running in production mode!") if Rails.env.production?
require "rspec/rails"

# Block ALL outbound HTTP during specs. Any test that needs to interact with
# an external API must stub at the boundary (Api.post / Api.request / etc.)
# or stub_request the URL explicitly — a real request will raise loudly via
# WebMock::NetConnectNotAllowedError instead of silently hitting prod traffic.
# `allow_localhost: true` keeps Capybara / Selenium working against the local
# test server.
require "webmock/rspec"
WebMock.disable_net_connect!(allow_localhost: true)

# Add additional requires below this line. Rails is not loaded until this point!

# Requires supporting ruby files with custom matchers and macros, etc, in
# spec/support/ and its subdirectories. Files matching `spec/**/*_spec.rb` are
# run as spec files by default. This means that files in spec/support that end
# in _spec.rb will both be required and run as specs, causing the specs to be
# run twice. It is recommended that you do not name files matching this glob to
# end with _spec.rb. You can configure this pattern with the --pattern
# option on the command line or in ~/.rspec, .rspec or `.rspec-local`.
#
# The following line is provided for convenience purposes. It has the downside
# of increasing the boot-up time by auto-requiring all files in the support
# directory. Alternatively, in the individual `*_spec.rb` files, manually
# require only the support files necessary.
#
Rails.root.glob("spec/support/**/*.rb").each { |f| require f }

# Checks for pending migrations and applies them before tests are run.
# If you are not using ActiveRecord, you can remove these lines.
created_test_database = false
begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::NoDatabaseError
  raise if created_test_database

  # This checkout's own test database (config/checkout_database.rb) isn't there yet, as for a
  # build that has just caught up with the change naming it. Made empty here; the retry loads
  # the schema into it.
  ActiveRecord::Tasks::DatabaseTasks.create_current("test")
  created_test_database = true
  retry
rescue ActiveRecord::PendingMigrationError
  # The schema is already loaded by now: what's pending is a migration file newer than
  # db/schema.rb. In a checkout shared by several sessions that is usually another session's
  # work in progress, so the run carries on against schema.rb rather than stopping everyone;
  # only specs touching the unmigrated tables fail. Running it here instead could record a
  # half-written migration as done, and its author's db:migrate would then skip it.
  pending = ActiveRecord::Base.connection_pool.migration_context.open.pending_migrations
  pending = pending.map { |migration| File.basename(migration.filename) }
  warn(
    <<~NOTE,
      \e[33mNot migrated yet, so specs run without: #{pending.join(", ")}
      Yours? RAILS_ENV=test bx rails db:migrate\e[0m
    NOTE
  )
end
RSpec.configure do |config|
  # Remove this line if you're not using ActiveRecord or ActiveRecord fixtures
  config.fixture_paths = [Rails.root.join("spec/fixtures").to_s]
  # `travel_to` / `freeze_time` for time-sensitive specs.
  config.include ActiveSupport::Testing::TimeHelpers

  # If you're not using ActiveRecord, or you'd prefer not to run each of your
  # examples within a transaction, remove the following line or assign false
  # instead of true.
  config.use_transactional_fixtures = true

  # You can uncomment this line to turn off ActiveRecord support entirely.
  # config.use_active_record = false

  # RSpec Rails can automatically mix in different behaviours to your tests
  # based on their file location, for example enabling you to call `get` and
  # `post` in specs under `spec/controllers`.
  #
  # You can disable this behaviour by removing the line below, and instead
  # explicitly tag your specs with their type, e.g.:
  #
  #     RSpec.describe UsersController, type: :controller do
  #       # ...
  #     end
  #
  # The different available types are documented in the features, such as in
  # https://relishapp.com/rspec/rspec-rails/docs
  config.infer_spec_type_from_file_location!

  # Filter lines from Rails gems in backtraces.
  config.filter_rails_from_backtrace!
  # arbitrary gems may also be filtered via:
  # config.filter_gems_from_backtrace("gem name")
  config.before(:suite) do
    rocco = User.find_or_create_by!(username: :rocco, role: :admin) { |u|
      u.password = :password
      u.password_confirmation = :password
    }
    rocco.chore_household ||
      ChoreHousehold.create!(owner_user: rocco, name: "#{rocco.username}'s Household").tap { rocco.reload }
  end
end
