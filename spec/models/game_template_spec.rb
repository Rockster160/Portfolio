require "rails_helper"

RSpec.describe GameTemplate do
  let(:user) { create(:user) }

  describe ".find_by_alias" do
    it "matches an exact alias, trimmed, for old ActionEvent names" do
      template = user.game_templates.create!(name: "Parks and Potions", aliases: ["Parks & Potions"])

      expect(described_class.find_by_alias(user, "Parks & Potions")).to eq(template)
      expect(described_class.find_by_alias(user, " Parks & Potions ")).to eq(template)
    end

    it "never folds Mycelia and Mycelia Cards together" do
      mycelia = user.game_templates.create!(name: "Mycelia")
      cards = user.game_templates.create!(name: "Mycelia Cards")

      expect(described_class.find_by_alias(user, "Mycelia")).to eq(mycelia)
      expect(described_class.find_by_alias(user, "Mycelia Cards")).to eq(cards)
    end

    it "returns nil for an unknown name" do
      expect(described_class.find_by_alias(user, "Nope")).to be_nil
    end
  end

  it "rejects a duplicate name for the same user" do
    user.game_templates.create!(name: "Catan")
    dup = user.game_templates.build(name: "Catan")

    expect(dup).not_to be_valid
  end

  describe "short key" do
    def key_for(name)
      user.game_templates.create!(name: name).short_key
    end

    it "is four letters shared out across the name's words, skipping minor words" do
      expect(key_for("FlameCraft")).to eq("FLCR")
      expect(key_for("Tea Dragon Society")).to eq("TDSO")
      expect(key_for("Ticket to Ride")).to eq("TIRI")
      expect(key_for("Wingspan")).to eq("WING")
      expect(key_for("Lord of the Rings: The Card Game")).to eq("LRCG")
    end

    it "leans the split one way, then trades the last letter for a digit, when a key is taken anywhere" do
      keys = Array.new(5) { create(:user).game_templates.create!(name: "Slime Colony").short_key }

      expect(keys).to eq(["SLCO", "SCOL", "SLIC", "SLC2", "SLC3"])
    end

    it "is never short, even for a short name" do
      expect(key_for("Yro")).to eq("YRO2")
    end

    it "is random letters for a name with nothing to spell it from" do
      expect(key_for("!!!")).to match(/\A[A-Z]{4}\z/)
    end

    it "stays the same when the game is renamed, so a printed label keeps working" do
      template = user.game_templates.create!(name: "Catan")
      template.update!(name: "Settlers of Catan")

      expect(template.reload.short_key).to eq("CATA")
    end
  end

  describe "phases" do
    let(:text) {
      <<~TEXT
        Emerge #E8A83E: Nodes Pulse, Springs Yield, [EMERGE] #E8A83E

        Swarm #D4644E (each player x2): 2, 1, 0
        Settle
      TEXT
    }

    it "reads one phase per line, with color, steps and each-player laps" do
      expect(described_class.parse_phases(text)).to eq([
        { name: "Emerge", color: "#e8a83e", steps: ["Nodes Pulse", "Springs Yield", "[EMERGE]"] },
        { name: "Swarm", color: "#d4644e", laps: 2, steps: ["2", "1", "0"] },
        { name: "Settle", steps: [] },
      ])
    end

    it "writes the lines back the way it reads them" do
      template = user.game_templates.create!(name: "Slime Colony", phases: described_class.parse_phases(text))

      expect(template.reload.phases_text).to eq(
        <<~TEXT.chomp,
          Emerge #e8a83e: Nodes Pulse, Springs Yield, [EMERGE]
          Swarm #d4644e (each player x2): 2, 1, 0
          Settle
        TEXT
      )
    end
  end

  describe "tags" do
    it "reads tags typed as text, lowercased, without a leading # or repeats" do
      expect(described_class.parse_tags("Chill, #party,\n competitive , chill,,")).to eq(
        ["chill", "party", "competitive"],
      )
    end

    it "is found by its name, an alias or a tag, every word typed narrowing it" do
      template = user.game_templates.create!(
        name:    "Wingspan",
        aliases: ["Birds"],
        tags:    ["chill", "engine building"],
      )

      expect(template).to be_matches("CHILL")
      expect(template).to be_matches("engine")
      expect(template).to be_matches("birds chill")
      expect(template).to be_matches("wing")
      expect(template).not_to be_matches("chill party")
      expect(template).to be_matches("  ")
    end
  end

  describe "changing the rules" do
    let(:template) { user.game_templates.create!(name: "Catan", dice: "2d6", win: :high) }
    let(:rules) { { "dice" => "2d6", "scoring" => "individual", "win" => "high", "auto_advance" => true } }

    def play(status, final_scores: {})
      user.game_plays.create!(
        game_template: template,
        client_uuid:   SecureRandom.uuid,
        name:          "Catan",
        status:        status,
        settings:      rules,
        players:       [{ "name" => "Ann" }, { "name" => "Bo" }],
        final_scores:  final_scores,
        winner_names:  final_scores.empty? ? [] : ["Ann"],
      )
    end

    it "reaches every play of the game, working out who won again under them" do
      going = play(:active)
      finished = play(:finished, final_scores: { "Ann" => 10, "Bo" => 4 })
      other = user.game_templates.create!(name: "Wingspan")
      elsewhere = user.game_plays.create!(
        game_template: other,
        client_uuid:   SecureRandom.uuid,
        name:          "Wingspan",
        settings:      rules,
        players:       [],
        status:        :finished,
        final_scores:  { "Ann" => 10, "Bo" => 4 },
        winner_names:  ["Ann"],
      )

      template.update!(win: :low, dice: "1d20")

      expect(going.reload.settings).to include("win" => "low", "dice" => "1d20")
      expect(finished.reload.settings).to include("win" => "low", "dice" => "1d20")
      expect(finished.winner_names).to eq(["Bo"])
      expect(elsewhere.reload.settings).to include("win" => "high", "dice" => "2d6")
      expect(elsewhere.winner_names).to eq(["Ann"])
    end

    it "changes the scoring only of a play still going" do
      going = play(:active)
      finished = play(:finished, final_scores: { "Ann" => 10, "Bo" => 4 })

      template.update!(scoring: :teams)

      expect(going.reload.settings["scoring"]).to eq("teams")
      expect(finished.reload.settings["scoring"]).to eq("individual")
    end

    it "leaves the plays alone when only the name or notes change" do
      finished = play(:finished, final_scores: { "Ann" => 10, "Bo" => 4 })

      expect { template.update!(name: "Catan Classic", setup_notes: "Shuffle") }.not_to(
        change { finished.reload.updated_at },
      )
    end
  end
end
