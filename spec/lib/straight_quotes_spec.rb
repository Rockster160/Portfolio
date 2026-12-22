require "rails_helper"

# Text in the app uses straight quotes. Code that has to recognize curly ones
# in what people or the model type writes them as escapes (`\u2019`), so a
# literal curly quote or its HTML entity anywhere in the source is copy.
RSpec.describe "Quotation marks in the source" do
  let(:curly_quotes) { /[\u201C\u201D\u2018\u2019]|&[lr][sd]quo;|&#82(?:16|17|20|21);/ }
  let(:source_globs) {
    [
      "app/{views,javascript/src,service,controllers,models,helpers,mailers,workers,channels}/**/*",
      "app/assets/stylesheets/**/*",
      "config/**/*.{yml,rb}",
      "lib/**/*",
    ]
  }

  it "has no curly quotes" do
    offenders = source_globs.flat_map { |glob| Dir.glob(Rails.root.join(glob)) }.uniq.filter_map { |path|
      next unless File.file?(path)

      lines = File.foreach(path).with_index(1).filter_map { |line, number|
        number if line.scrub.match?(curly_quotes)
      }
      "#{path.delete_prefix("#{Rails.root}/")}:#{lines.join(",")}" if lines.any?
    }

    expect(offenders).to be_empty, "straight quotes only, curly ones in:\n#{offenders.join("\n")}"
  end
end
