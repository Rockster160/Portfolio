require "rails_helper"

# A mood held from Arcana (Familiar.mood) on the hearth: no bubble, the pet just wears
# it - one face per pet - for as long as it stands.
RSpec.describe "Hearth moods" do
  let(:result) { JsRunner.output("spec/javascript/hearth_mood_runner.js") }

  it "holds a mood aimed at the hearth, with no bubble" do
    expect(result["held"]).to eq(
      "hearth-mood:busy" => { "face" => { "byte" => "nerd", "moss" => "happy" }, "strength" => 60 },
    )
    expect(result["bubbleHidden"]).to be(true)
  end

  it "keeps it beside an omen, which wears its own mood's faces" do
    expect(result["with_omen"]["bubble"]).to eq("Gate open")
    expect(result["with_omen"]["held"]).to include(
      "hearth-mood:busy" => hash_including("strength" => 60),
      "hearth-omen"      => hash_including("face" => { "byte" => "sleeping" }),
    )
  end

  it "lets it go once resolved" do
    expect(result["resolved"]).to eq({})
  end
end
