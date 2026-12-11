require "rails_helper"

# The editor builds every method's inputs from schema.txt, reading the args up
# to the last `)` on the line. A `)` in the description after `//` pulled the
# words before it in as args, each drawn as "undefined", and running or saving
# the spell sent them as `undefined` arguments.
RSpec.describe "Arcana editor schema" do
  let(:result) { JsRunner.output("spec/javascript/arcana_schema_runner.js") }

  it "reads a method's args without the parenthesis in its description" do
    expect(result.dig("sound", "args")).to eq('"Hearth" ["Desk" "Whisper" "all" *] BR Sound')
    expect(result.dig("sound", "count")).to eq(4)
    expect(result.dig("sound", "returns")).to eq("Boolean")
  end

  it "keeps every description out of every method's args" do
    expect(result["carrying"]).to eq([])
  end
end
