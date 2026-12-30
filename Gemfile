source "https://rubygems.org"

gem "pg", "1.3.5"
gem "rails", "8.0.5.2"

gem "bootsnap", "~> 1.27", ">= 1.27.1"
gem "coffee-rails", "5.0.0"
gem "dotenv-rails", "2.7.6"
gem "jbuilder", "~> 2.0"
gem "jquery-rails", "4.5.0"
gem "jquery-ui-rails", "8.0.1"
gem "jsbundling-rails", "1.0.2"
gem "sass-rails", "6.0.0"
gem "sprockets", "~>3.0"
gem "uglifier", ">= 1.3.0"

gem "autoprefixer-rails", "10.4.7.0"
gem "faker", "2.21.0"
gem "font-awesome-rails", "4.7.0.9"
gem "gmaps4rails", "2.1.2"
gem "httparty", "0.25.1"
gem "json", "~> 2.3"
gem "puma", "~> 7.2"
gem "redis", "4.6.0"
gem "redis-namespace", "1.8.2"
gem "sidekiq", "6.5.12"
gem "sidekiq-cron", "2.4.0"
gem "sprockets-rails", "3.4.2"
gem "touchpunch-rails", "1.0.3"
gem "twilio-ruby", "~> 7.14"
gem "underscore-rails", "1.8.3"

gem "aws-sdk-s3", "~> 1.208"
gem "bcrypt", "3.1.22"
gem "capybara", "3.40.0"
gem "chroma", "0.2.0"
gem "chronic", "0.10.2"
gem "erubis", "2.7.0"
gem "exception_notification", "5.0.1"
gem "fugit", "~> 1.11", ">= 1.11.1"
# Normalizes Familiar image uploads (HEIC -> JPEG, downscale). Needs ImageMagick
# with the heic delegate on the box; ImageNormalizer degrades gracefully
# when it's missing rather than storing something no model can read.
gem "image_processing", "~> 2.3"
gem "inline_svg", "1.8.0"
gem "jwt", "~> 3.3", ">= 3.3.1"
gem "kaminari", "1.2.2"
gem "launchy", "2.5.0"
# image_processing leaves its image libraries to the app.
gem "mini_magick", "~> 5.0"
gem "numbers_in_words", "1.0.1"
gem "oily_png", "1.2.1"
gem "pghero", "~> 3.1.0"
gem "prawn", "~> 2.5"
gem "pg_query", ">= 2"
gem "poltergeist", "1.18.1"
gem "rack-attack"
gem "rails_autolink", "1.1.6"
gem "rest-client", "2.1.0"
gem "rqrcode", "2.1.2"
gem "ruby-openai"
# Active Storage analyzes uploaded images with it.
gem "ruby-vips", "~> 2.3", require: false
gem "selenium-webdriver"
gem "sidekiq-unique-jobs"
gem "slack-notifier", "2.4.0"
# Stops a migration the previous release can't run beside.
gem "strong_migrations", "~> 2.3"
gem "web-push", "3.1.0"
gem "with_advisory_lock"

gem "doorkeeper", "~> 5.9", ">= 5.9.1"
gem "rubocop", "1.81"
gem "rubocop-factory_bot", require: false
gem "rubocop-rails", require: false
gem "rubocop-rspec", require: false

# Dependency
# > cap dependencies
# == Used for ssh keys using capistrano
gem "bcrypt_pbkdf"
gem "ed25519"
# / cap dependencies
# gem "pretty_logger", path: "../pretty_logger"
gem "pretty_logger", "1.4.6"
# Arcana Parser gems
gem "dentaku"

# Needed in prod so that we can deploy via SSH
gem "capistrano", require: false
gem "capistrano3-puma",   "~> 7.1", require: false
gem "capistrano-bundler", require: false
gem "capistrano-dotenv",  require: false
gem "capistrano-rails",   require: false
gem "capistrano-rbenv",   require: false
gem "capistrano-sidekiq", require: false

group :development, :test do
  gem "annotaterb"
  gem "better_errors", "2.9.1"
  gem "factory_bot_rails"
  gem "listen", "3.7.1"
  gem "pry-byebug", "3.10.1"
  gem "pry-rails", "0.3.11"
  gem "rspec-rails", "6.1.2"
  gem "simplecov", "0.21.2", require: false, group: :test
  gem "spring", "4.0.0"
  gem "spring-commands-rspec", "1.0.4"
  gem "timecop", "0.9.5"
  gem "webmock", "3.23.1", require: false
end

gem "liquid", "~> 5.13"

gem "net-http2", "~> 0.19"
