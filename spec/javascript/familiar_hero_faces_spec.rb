require "rails_helper"

# The hero shows the strongest face that wants it, the mood included. A
# dream's is weak: it shows only while nothing else is held and the pet's mood
# is idle, and comes back once the pet is idle again - unless it was raised
# strong enough to beat a mood.
RSpec.describe "Familiar hero face strengths" do
  let(:hero_module) { Rails.root.join("app/javascript/src/pages/familiar/hero.js").to_s }
  let(:result) {
    JsRunner.eval_module(<<~JS)
      const { initFamiliarHero, FACE_STRENGTH } = await import(#{hero_module.to_json});
      const el = { dataset: { familiarAwakeExpression: "neutral", familiarTheme: "byte" }, querySelector: () => null };
      const hero = initFamiliarHero({ hero: el });
      const face = () => el.dataset.familiarExpression;
      const out = {};

      hero.setExpression("neutral");
      hero.holdExpression("hearth-dream", "thinking", FACE_STRENGTH.dream);
      out.idle = face();
      hero.setExpression("happy");
      out.mood = face();
      hero.setExpression("neutral");
      out.idle_again = face();
      hero.holdExpression("hearth-omen", "pounce", FACE_STRENGTH.omen);
      out.omen = face();
      hero.releaseExpression("hearth-omen");
      out.omen_gone = face();
      hero.releaseExpression("hearth-dream");
      out.dream_gone = face();

      hero.setExpression("happy");
      hero.holdExpression("hearth-dream", "eager", FACE_STRENGTH.mood + 5);
      out.strong_dream = face();
      hero.holdExpression("hearth-omen", "pounce", FACE_STRENGTH.mood - 5);
      out.weak_omen = face();
      hero.holdExpression("hearth-mood:busy", { byte: "nerd", tiko: "focused" }, 60);
      out.held_mood = face();
      hero.setTheme("tiko");
      out.held_mood_tiko = face();
      hero.setTheme("moss");
      out.held_mood_moss = face();

      hero.holdExpression("sleep", "sleeping", FACE_STRENGTH.sleep);
      hero.holdExpression("hearth-omen", "pounce", 100);
      out.asleep_over_strongest = face();
      hero.setExpression("thinking", { transient: true });
      out.asleep_over_thinking = face();
      hero.flashExpression("grin", 30);
      out.asleep_over_flash = face();
      hero.releaseExpression("sleep");
      out.awake = face();

      process.stdout.write(JSON.stringify(out));
    JS
  }

  # The hearth picks the face it opens on in Ruby and settles in JS, so the two
  # have to rank faces the same way or the pet changes face once the page loads.
  it "ranks faces the same as Familiar::FaceStrength" do
    js = JsRunner.eval_module(
      <<~JS,
        const { FACE_STRENGTH } = await import(#{hero_module.sub("hero.js", "face_strength.js").to_json});
        process.stdout.write(JSON.stringify(FACE_STRENGTH));
      JS
    )
    ruby = %i[idle dream mood omen sleep].to_h { |name|
      [name.to_s, Familiar::FaceStrength.const_get(name.upcase)]
    }

    expect(js).to eq(ruby)
  end

  it "thinks over an idle mood" do
    expect(result["idle"]).to eq("thinking")
    expect(result["idle_again"]).to eq("thinking")
  end

  it "gives way to any real mood" do
    expect(result["mood"]).to eq("happy")
  end

  it "gives way to a held face, and returns after it" do
    expect(result["omen"]).to eq("pounce")
    expect(result["omen_gone"]).to eq("thinking")
  end

  it "shows a dream over a real mood when it was raised stronger than one" do
    expect(result["strong_dream"]).to eq("eager")
  end

  it "keeps the stronger face when a weaker omen arrives, and gives way to a stronger held mood" do
    expect(result["weak_omen"]).to eq("eager")
    expect(result["held_mood"]).to eq("nerd")
  end

  it "wears a held mood as the face of whichever pet is showing, and passes over one with none" do
    expect(result["held_mood_tiko"]).to eq("focused")
    expect(result["held_mood_moss"]).to eq("eager")
  end

  it "shows asleep over everything, the strongest omen and a passing face included" do
    expect(result["asleep_over_strongest"]).to eq("sleeping")
    expect(result["asleep_over_thinking"]).to eq("sleeping")
    expect(result["asleep_over_flash"]).to eq("sleeping")
    expect(result["awake"]).to eq("pounce")
  end

  it "rests on the mood once the dream is gone" do
    expect(result["dream_gone"]).to eq("neutral")
  end

  # A tap's laugh shows for a moment over everything, and whatever changed
  # underneath meanwhile shows when it ends.
  describe "a flash" do
    let(:flash) {
      JsRunner.eval_module(<<~JS)
        globalThis.window = globalThis;
        const { initFamiliarHero, FACE_STRENGTH } = await import(#{hero_module.to_json});
        const el = { dataset: { familiarAwakeExpression: "neutral", familiarTheme: "byte" }, querySelector: () => null };
        const hero = initFamiliarHero({ hero: el });
        const face = () => el.dataset.familiarExpression;
        const wait = (ms) => new Promise((r) => setTimeout(r, ms));
        const out = {};

        hero.setExpression("neutral");
        hero.holdExpression("hearth-dream", "thinking", FACE_STRENGTH.dream);
        hero.flashExpression("grin", 30);
        out.over_dream = face();
        hero.setExpression("happy");
        hero.releaseExpression("hearth-dream");
        out.through_changes = face();
        await wait(60);
        out.after = face();

        hero.flashExpression("grin", 30);
        hero.setExpression("thinking", { transient: true });
        out.ended_by_thinking = face();
        await wait(60);
        out.thinking_kept = face();

        process.stdout.write(JSON.stringify(out));
      JS
    }

    it "shows over a dream and through a mood change, then settles on the new mood" do
      expect(flash["over_dream"]).to eq("grin")
      expect(flash["through_changes"]).to eq("grin")
      expect(flash["after"]).to eq("happy")
    end

    it "gives way to a transient overlay" do
      expect(flash["ended_by_thinking"]).to eq("thinking")
      expect(flash["thinking_kept"]).to eq("thinking")
    end
  end
end
