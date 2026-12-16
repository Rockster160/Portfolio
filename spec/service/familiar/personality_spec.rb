require "rails_helper"

RSpec.describe Familiar::Personality do
  # Ages are counted in local calendar days, so a clock near midnight or a DST
  # change would move "3.weeks.ago" onto a different day.
  around { |example| travel_to(Time.utc(2026, 9, 16, 18, 0)) { example.run } }

  # The pet theme is per-conversation, so the persona is keyed off the familiar
  # conversation's theme, not the user.
  def familiar_convo(user, theme)
    convo = user.conversations.create!(mode: :familiar)
    convo.update!(familiar_theme: theme)
    convo
  end

  describe ".for assembling the prompt" do
    # A term of address is a vocative: clause-final after a comma ("Sorry,
    # love."). "nice, love that for you" is the verb and stays. Naming one in a
    # ban list teaches it just the same.
    let(:endearments) { %w[love babe baby honey hon sweetheart sweetie dear darling cutie] }

    let(:broken_device) {
      /
        \b(?:camera|doorbell|printer|thermostat|blinds?|tv|garage|gate)\b[^.\n]{0,60}
        \b(?:didn(?:'|’)?t|couldn(?:'|’)?t|isn(?:'|’)?t|won(?:'|’)?t|failed|broken|offline|unavailable)\b
      /ix
    }

    # Replies in Familiar's own voice that, once quoted in the prompt, came back
    # out of it as claims about the house.
    let(:echoed) {
      [
        "I couldn't get a frame from the backyard camera",
        "119 chores left",
        "Wednesday at 11:00 AM",
        "Starting the car and setting it to 72.",
        "Lights are off.",
        "Reminder's set for 6.",
        "The gate's been shut since about 9",
        "I don't have a deploy watcher wired up",
        "I can't verify the gate from here",
        "I can't check that from here",
        "I can't change that now that it's marked",
        "I can't make a sound",
        "I've put the person doorbell watch on the remove-row",
        "I parked your tomatoes reminder",
        "the flower bed one is tomorrow at 8",
        "lined up to pop in every half hour until 6:30 PM",
        "I've got a watch on the dryer stop call already",
        "Set for 4 — assuming today.",
        "Put it on the Shopping list, since that's where the food usually goes.",
        "Read that as the front door.",
        "I don't have a `prep printer` ritual",
      ]
    }

    it "loads each theme's own persona, fills every placeholder and names no endearment", :aggregate_failures do
      Familiar::Themes.all.each_key do |theme|
        user = theme.to_s == "byte" ? User.me : create(:user)
        prompt = described_class.for(user, conversation: familiar_convo(user, theme.to_s))

        expect(prompt).to include("You are #{theme.to_s.capitalize}."), theme.to_s
        expect(prompt).not_to match(/\{\{[A-Z_]+\}\}/), theme.to_s
        endearments.each { |word|
          expect(prompt).not_to match(/,\s*#{word}\s*["”]?[.!?]/i), "#{theme}: #{word} as an address"
          expect(prompt).not_to match(/`#{word}`/i), "#{theme}: #{word} named in a ban list"
        }
      end
    end

    # The face is read off the conversation by Familiar::Sentiment, so the marker
    # protocol must not come back into the prompt.
    it "hands the model no face marker, echoed reply or claim about a device", :aggregate_failures do
      prompt = described_class.for(User.me, conversation: familiar_convo(User.me, "byte"))

      expect(prompt).not_to include("[[mood:", "set_mood")
      expect(echoed.select { |line| prompt.include?(line) }).to be_empty
      expect(prompt.scan(broken_device)).to be_empty
    end
  end

  describe ".for what they are carrying" do
    let(:prompt) { described_class.for(User.me, conversation: familiar_convo(User.me, "byte")) }

    def lore(content, **attrs)
      Lore.create!({ user: User.me, content: content, severity: 70 }.merge(attrs))
    end

    it "carries a heavy thing inline with how long ago it was said" do
      lore("Sandbox: the fig tree in the sandbox is dying", created_at: 3.weeks.ago)

      expect(prompt).to include("(3 weeks) Sandbox: the fig tree in the sandbox is dying")
    end

    # The briefing is a rundown of the day with nothing following it, so the
    # section is not shipped there at all.
    it "is not shipped to the Today briefing" do
      lore("Sandbox: the fig tree in the sandbox is dying")
      briefing = described_class.for(
        User.me, conversation: familiar_convo(User.me, "byte"), briefing: true
      )

      expect(briefing).not_to include("the fig tree in the sandbox is dying")
      expect(briefing).not_to include("What #{User.me.first_name} is carrying")
    end

    it "leaves out light, not-yet-relevant and resolved ones", :aggregate_failures do
      lore("Sandbox: a fig needs picking", severity: Lore::CARRY_FLOOR - 1)
      lore("Sandbox: the fig tree is being cut down", relevant_at: 2.weeks.from_now)
      lore("Sandbox: the fig tree was dying", status: :done)

      expect(prompt).not_to include("a fig needs picking")
      expect(prompt).not_to include("the fig tree is being cut down")
      expect(prompt).not_to include("the fig tree was dying")
      expect(prompt).not_to include("What #{User.me.first_name} is carrying")
    end

    # Preferences are already inline via `always_loaded`; stash has its own
    # block. Either one here would have the pet reading it twice.
    it "does not repeat a preference or a stashed thought" do
      lore("Sandbox: figs are to be picked by hand", kind: :preference)
      lore("Sandbox: think about a second fig tree", kind: :stash)

      expect(prompt.scan("figs are to be picked by hand").length).to eq(1)
      expect(prompt.scan("think about a second fig tree").length).to eq(1)
    end

    it "stays bounded, heaviest first" do
      (Lore::CARRY_LIMIT + 2).times { |i| lore("Sandbox: fig #{i}", severity: 51 + i) }

      carried = (0...(Lore::CARRY_LIMIT + 2)).select { |i| prompt.include?("Sandbox: fig #{i}") }
      expect(carried.length).to eq(Lore::CARRY_LIMIT)
      expect(carried).not_to include(0)
    end
  end

  describe ".for dated things whose day has just been" do
    let(:convo) { familiar_convo(User.me, "byte") }
    let(:prompt) { described_class.for(User.me, conversation: convo) }

    def dated(content, severity: 20, kind: :followup, **attrs)
      Lore.create!({ user: User.me, content: content, severity: severity, kind: kind }.merge(attrs))
    end

    it "keeps one in view while it's fresh, saying when it was" do
      dated("Sandbox: interview with Brightwheel", relevant_at: 1.day.ago)

      expect(prompt).to include("(yesterday) Sandbox: interview with Brightwheel")
    end

    it "leaves out old, unreached, light, asked-about and resolved ones", :aggregate_failures do
      dated("Sandbox: interview with Pura", relevant_at: 5.days.ago)
      dated("Sandbox: interview with Podium", relevant_at: 1.day.from_now)
      dated("Sandbox: feed the fish", severity: 5, relevant_at: 1.day.ago)
      dated("Sandbox: interview with Aledade", relevant_at: 1.day.ago, checked_in_at: 1.hour.ago)
      dated("Sandbox: interview with River", relevant_at: 1.day.ago, status: :done)

      expect(prompt).not_to include("Sandbox: interview")
      expect(prompt).not_to include("Sandbox: feed the fish")
      expect(prompt).not_to include("## Came round lately")
    end

    it "is not shipped to the Today briefing or a hearth", :aggregate_failures do
      dated("Sandbox: interview with Brightwheel", relevant_at: 1.day.ago)
      briefing = described_class.for(User.me, conversation: convo, briefing: true)
      allow(convo).to receive(:hearth?).and_return(true)

      expect(briefing).not_to include("interview with Brightwheel")
      expect(described_class.for(User.me, conversation: convo)).not_to include("interview with Brightwheel")
    end
  end

  # A preference read back in the relative words it was written in reads as
  # though the count started this morning, so each one carries its age.
  it "dates each always-loaded preference by when it was said", :aggregate_failures do
    Lore.create!(user: User.me, content: "Sandbox: the figs are about 6 days off", kind: :preference, created_at: 5.days.ago)
    Lore.create!(user: User.me, content: "Sandbox: figs are picked by hand", kind: :preference)

    prompt = described_class.for(User.me, conversation: familiar_convo(User.me, "byte"))

    expect(prompt).to include("(5 days) Sandbox: the figs are about 6 days off")
    expect(prompt).to include("(today) Sandbox: figs are picked by hand")
  end

  # A sample reply in a persona file gets borrowed verbatim. Tone samples carry
  # no fact and cost nothing; a sample carrying a VALUE (a time, a duration, a
  # tally) brings an unchecked claim about the person's day along with it.
  #
  # Scoped to the companion's own files. `tone_profiles/` describes how the PERSON
  # writes, so a time in one of those is a quote of them rather than a reply
  # waiting to be sent.
  describe "the sample replies in each persona file" do
    persona_files = Rails.root.glob("app/service/familiar/companions/*/persona.md")

    # Shapes that only ever appear as a made-up quantity. A number the person
    # themselves said is fine and common ("set a timer for 10", "remind me to
    # fetch Ryker at 3"), so a bare digit is deliberately not one of these.
    fabricated = {
      "a clock time"       => /\b\d{1,2}:\d{2}\s*(?:[ap]\.?m\.?)?/i,
      "a spelled-out hour" => /\b(?:half|quarter)\s+(?:past\s+)?(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b/i,
      "a made-up duration" => /\b(?:about|in|for|another)\s+(?:a\s+couple\s+of|a\s+few|\w+teen|twenty|thirty|forty|fifty|ten|five)\s+(?:more\s+)?(?:minutes|hours|days|weeks|months)\b/i,
      "an invented tally"  => /\b(?:second|third|fourth|fifth|sixth)\s+\w+\s+this\s+(?:week|month)\b/i,
      "an invented streak" => /\bevery\s+day\s+for\s+\w+\s+days\b/i,
    }

    # Backticked and double-quoted runs long enough to be a sentence rather than a
    # single word of vocabulary.
    def samples_in(path)
      File.read(path).scan(/`([^`\n]{12,})`|"([^"\n]{12,})"/).flatten.compact
    end

    it "hands the model no sample reply carrying a made-up value, in any companion's persona", :aggregate_failures do
      expect(persona_files.map { |p| p.dirname.basename.to_s }).to match_array(Familiar::Themes.keys.map(&:to_s))

      persona_files.each do |path|
        name = path.dirname.basename.to_s
        fabricated.each do |label, pattern|
          caught = samples_in(path).grep(pattern)

          expect(caught).to be_empty,
            "#{name} offers #{label} inside a sample the model can send verbatim: " \
            "#{caught.inspect}. Describe the shape instead, and say the figure comes " \
            "from the record."
        end
      end
    end
  end
end
