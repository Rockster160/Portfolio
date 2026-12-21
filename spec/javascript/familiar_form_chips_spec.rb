require "rails_helper"

# A `chips` summons question in a Familiar thread: one radio per choice so only one
# can be picked, each carrying its own color, and the picked one is what posts.
RSpec.describe "Familiar form chips" do
  let(:result) { JsRunner.output("spec/javascript/familiar_form_chips_runner.js") }
  let(:chips) { result["chips"] }

  it "draws one radio per choice, in one group, reading as its label when it has one" do
    expect(chips.pluck("text")).to eq(%w[Me Eve Chelsea])
    expect(chips.pluck("type").uniq).to eq(["radio"])
    expect(chips.pluck("group").uniq.length).to eq(1)
  end

  it "colors the chips that have a color and leaves the rest to the accent" do
    expect(chips.pluck("color")).to eq(["#0160FF", nil, "#A082D9"])
  end

  it "opens on the default" do
    expect(chips.select { |c| c["checked"] }.pluck("text")).to eq(["Eve"])
  end

  it "posts the chip that was tapped" do
    expect(result["posted"].first["body"]["form"]).to eq("Who did it?" => "Alchemibluum")
  end

  it "lets go of the picked chip when none has to be picked and it's tapped again" do
    expect(result["pickedBefore"]).to be(true)
    expect(result["unpicked"]).to be(true)
    expect(result["posted"].second["body"]["form"]).to eq("Container" => "")
  end
end
