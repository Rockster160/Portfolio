require_relative "boot"

require "rails/all"

require_relative "../lib/middleware/catch_malformed_request_middleware"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Portfolio
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 7.0

    config.global_id.app = "Portfolio"

    config.secret_key_base = ENV.fetch("PORTFOLIO_SECRET", nil)
    config.active_record.belongs_to_required_by_default = true
    config.action_controller.default_protect_from_forgery = true
    config.assets.quiet = true

    config.action_cable.mount_path = "/cable"

    config.autoload_paths += ["#{config.root}/app/service"]

    # Talent files under app/service/familiar/talents/ don't define constants —
    # they only call `Familiar::Talents.register(...)` at load time. Zeitwerk would
    # otherwise raise Zeitwerk::NameError on eager_load looking for e.g.
    # Familiar::Talents::AddAgendaItem. The familiar_talents initializer explicitly
    # `load`s each file after boot.
    Rails.autoloaders.main.ignore("#{config.root}/app/service/familiar/talents")

    # Each companion is a folder (companions/bloom/) holding its class file
    # (bloom.rb → Familiar::Companions::Bloom, so the folder is collapsed) and its
    # voice_lines.rb, which is a DSL file Familiar::Companion reads rather than a
    # constant.
    Rails.autoloaders.main.collapse("#{config.root}/app/service/familiar/companions/*")
    Rails.autoloaders.main.ignore("#{config.root}/app/service/familiar/companions/*/voice_lines.rb")

    config.after_initialize do
      require "#{config.root}/app/service/colorize.rb"
      require "#{config.root}/app/service/better_json.rb"
    end

    config.middleware.use ::CatchMalformedRequestMiddleware
  end
end
