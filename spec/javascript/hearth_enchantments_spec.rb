# A hearth tablet running its own enchantments (hearth_enchantments.js):
# presses acted on at once and queued for the server, Home Assistant changes
# taken once each, and timers that keep going with the server gone. Driven by
# hearth_enchantments_runner.js.
RSpec.describe "hearth_enchantments.js" do
  let(:out) { JsRunner.output("spec/javascript/hearth_enchantments_runner.js") }

  it "acts on a press at once and queues the press, never a shift, for the server" do
    expect(out["press"]["sleep"]).to eq("napping")
    expect(out["press"]["played"]).to eq([%w[face sleeping]])
    request = out["press"]["requests"].sole
    expect(request["url"]).to eq("/familiar/hearth/54/enchantments/presses")
    expect(request["body"]).to include("instance" => "Pup", "button" => "Pup Nap Toggle", "choice" => 1)
    expect(request["body"]).not_to have_key("shift")
    expect(out["unknown_button"]).to be_nil
  end

  it "keeps a press that hasn't landed over a newer server copy, and drops it once it has" do
    expect(out["pending_kept"]).to eq("napping")
    expect(out["after_landed"]).to eq("awake")
  end

  it "takes each Home Assistant change once, and only the state it waits for" do
    expect(out["hass"]).to eq("first" => "napping", "repeat" => "napping", "off" => "napping", "next" => "awake")
  end

  it "ends a quiet spell by itself with the server gone, playing what's meant for when it's gone" do
    expect(out["quiet"]).to include("volume" => "quiet", "before_end" => "quiet", "after_end" => "normal")
    expect(out["quiet"]["played"]).to eq([["hass", "light", "turn_on", "light.lamp"], ["say", "Quiet's over"]])
    expect(out["online_quiet"]["played"]).to eq([["hass", "light", "turn_on", "light.lamp"]])
  end

  it "carries on from what it kept after a reload with no server" do
    expect(out["reloaded"]).to eq("sleep" => "awake", "press" => true, "after" => "napping")
  end
end
