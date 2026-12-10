require "rails_helper"

# A repeating yell plays its sound again and again while it stands, and stops
# the moment it leaves the board's list.
RSpec.describe "Repeating yell rings" do
  def run(steps)
    JsRunner.eval_module(<<~JS)
      const { initYellRings } = await import(#{Rails.root.join("app/javascript/src/pages/byte/buddy/yell_rings.js").to_s.to_json});
      const played = [];
      const timers = new Map();
      let next = 0;
      const rings = initYellRings({
        play: (notes) => played.push(notes[0][1]),
        every: (fn, ms) => { next += 1; timers.set(next, { fn, ms }); return next; },
        cancel: (id) => timers.delete(id),
      });
      const tick = () => timers.forEach((t) => t.fn());
      const out = [];
      for (const step of #{steps.to_json}) {
        if (step === "tick") tick();
        else if (step === "stop") rings.stop();
        else rings.sync(step);
        out.push({ played: played.length, ringing: rings.ringing(), gaps: Array.from(timers.values()).map((t) => t.ms) });
      }
      console.log(JSON.stringify(out));
    JS
  end

  let(:cry) { [[150, 640, 0.22, "triangle"], [900, 0, 0, nil]] }
  let(:nails) { { key: "alarm:1", raised_at: "2026-12-10T19:00:00.000Z", body: "Nails", sound: cry, repeat: true } }

  it "rings at once, again each gap, and stops when the yell leaves", :aggregate_failures do
    result = run([[nails], "tick", "tick", [nails], []])

    expect(result.pluck("played")).to eq([1, 2, 3, 3, 3])
    expect(result[0]["ringing"]).to eq(["alarm:1:2026-12-10T19:00:00.000Z"])
    expect(result[0]["gaps"]).to eq([1050])
    expect(result.last["ringing"]).to be_empty
    expect(result.last["gaps"]).to be_empty
  end

  it "leaves a one-off or silent yell to ring by itself, or not at all" do
    once = nails.merge(repeat: nil)
    silent = nails.merge(sound: nil)

    expect(run([[once, silent]]).first).to include("played" => 0, "ringing" => [])
  end

  it "stops everything on a tap" do
    expect(run([[nails], "stop", "tick"]).last).to include("played" => 1, "ringing" => [])
  end
end
