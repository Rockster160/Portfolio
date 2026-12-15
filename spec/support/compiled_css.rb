require "json"
require "open3"

# The compiled Familiar stylesheet, compiled ONCE for the whole suite run.
#
# spec/assets/familiar_stylesheet_spec.rb asserts properties of the whole
# cascade rather than of any one declaration, so it needs the real compiled
# output; a compile is a subprocess of about half a second, so every example
# shares one. Frozen, because a shared copy is only safe if nothing writes to it.
module CompiledCss
  RUNNER = "spec/assets/familiar_css_runner.rb".freeze

  def self.rules
    @rules ||= (
      stdout, stderr, status = Open3.capture3(
        "bundle", "exec", "ruby", Rails.root.join(RUNNER).to_s, chdir: Rails.root.to_s
      )
      raise "#{RUNNER} failed: #{stderr}" unless status.success?

      JSON.parse(stdout).each(&:freeze).freeze
    )
  end

  # Every rule that sets a font-size, which is the only kind the scaling spec
  # has an opinion about.
  def self.sized
    @sized ||= rules.select { |rule| rule["font_size"].present? }.freeze
  end
end
