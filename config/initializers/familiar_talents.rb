# Explicitly require every talent declaration so their `Familiar::Talents.register`
# side effects fire at boot. Zeitwerk doesn't autoload these files because
# they don't define constants — they just mutate the registry.
Rails.application.config.after_initialize do
  Dir[Rails.root.join("app/service/familiar/talents/*.rb")].sort.each { |f| load f }
end
