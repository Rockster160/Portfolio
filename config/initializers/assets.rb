# Be sure to restart your server when you modify this file.

# Version of your assets, change this if you want to expire all your assets.
Rails.application.config.assets.version = "1.0"

# Add additional assets to the asset load path.
# Rails.application.config.assets.paths << Emoji.images_path
# Add Yarn node_modules folder to the asset load path.
Rails.application.config.assets.paths << Rails.root.join("node_modules")
Rails.application.config.assets.paths << Rails.root.join("app/assets/fonts")
Rails.application.config.assets.paths << Rails.root.join("*.svg")
Rails.application.config.assets.precompile += %w[support/*]
Rails.application.config.assets.precompile += %w[pages/random/*]
Rails.application.config.assets.precompile += %w[individual/**/*]
Rails.application.config.assets.precompile += %w[quick_actions.css]
# Arcana specific JS
Rails.application.config.assets.precompile += %w[arcana.js]
Rails.application.config.assets.precompile += %w[arcana_run_modal.js]
Rails.application.config.assets.precompile += %w[sortable_standalone.js]
Rails.application.config.assets.precompile += %w[arcana.css]
# The shared icon square, for pages on the quick-actions layout
Rails.application.config.assets.precompile += %w[icon_field.js]
# Autofill off, for the layouts that skip application.js
Rails.application.config.assets.precompile += %w[no_autofill.js]
Rails.application.config.assets.precompile += %w[session.js]

# Precompile additional assets.
# application.js, application.css, and all non-JS/CSS in the app/assets
# folder are already added.
# Rails.application.config.assets.precompile += %w( admin.js admin.css )

# Every pixel font size follows Text size on the pages that set it.
require Rails.root.join("lib/text_size_css").to_s
Rails.application.config.assets.configure { |env|
  env.register_postprocessor("text/css", TextSizeCss)
}
