require "rails_helper"

# `Familiar.mood` with no groups is a look on the person's own pet, worn in their
# own threads; one with groups belongs to the hearths those groups name.
RSpec.describe "Own pet moods" do
  let(:result) {
    JsRunner.eval_module(<<~JS)
      const { initOwnMoods } = await import(#{Rails.root.join("app/javascript/src/pages/familiar/own_moods.js").to_s.to_json});
      const calls = [];
      const hero = {
        holdExpression: (key, faces, strength) => calls.push(["hold", key, faces, strength]),
        releaseExpression: (key) => calls.push(["release", key]),
      };
      const sick = { key: "sick", body: null, faces: { byte: "sad" }, strength: 20, groups: [] };
      const aimed = { key: "whisper", body: null, faces: { byte: "eager" }, strength: 60, groups: ["Whisper"] };
      const words = { key: "gate", body: "Gate open", faces: { byte: "playful" }, groups: [] };

      const own = initOwnMoods({ hero, hearth: false });
      own.setOmens([sick, aimed, words]);
      const held = calls.splice(0);
      own.setOmens([]);
      const released = calls.splice(0);

      initOwnMoods({ hero, hearth: true }).setOmens([sick]);
      process.stdout.write(JSON.stringify({ held, released, onHearth: calls }));
    JS
  }

  it "holds only a wordless look aimed at no hearth, at its own strength" do
    expect(result["held"]).to eq([["hold", "own-mood:sick", { "byte" => "sad" }, 20]])
  end

  it "lets it go once it no longer stands" do
    expect(result["released"]).to eq([["release", "own-mood:sick"]])
  end

  it "never wears one on a hearth" do
    expect(result["onHearth"]).to be_empty
  end
end
