require "rails_helper"

RSpec.describe Familiar::TalentIndex do
  let(:user) { User.me }

  def names(schemas)
    schemas.pluck(:name).map(&:to_sym)
  end

  describe "summaries" do
    # The summary is all the model sees of an unopened talent, so a talent
    # without one is a talent nothing can choose.
    it "gives every registered talent a short one" do
      Familiar::Talents.all.each { |talent| # rubocop:disable Rails/FindEach -- an Array, not a relation
        expect(talent[:summary]).to be_present, "#{talent[:name]} has no summary"
        expect(talent[:summary].length).to be <= Familiar::Talents::SUMMARY_MAX, "#{talent[:name]}'s summary is too long"
      }
    end

    it "refuses to register a talent without one" do
      expect {
        Familiar::Talents.register(
          name:        :spec_unsummarized,
          summary:     " ",
          description: "spec-only",
          args:        {},
          confirm:     ->(_p, _c) { { summary: "x", resolved: {} } },
          label:       ->(_p, _c) { "x" },
          execute:     ->(_p, _c) { {} },
          receipt:     ->(_r, _c) { "x" },
        )
      }.to raise_error(ArgumentError, /summary/)
      expect(Familiar::Talents.known?(:spec_unsummarized)).to be(false)
    end
  end

  describe ".schemas" do
    let(:stage_one) { described_class.schemas(user: user) }
    let(:indexed)   { described_class.indexed(user: user) }
    let(:always)    { Familiar::Talents.offered(user: user).select { |talent| Familiar::Talents.always?(talent) } }

    def schema_for(schemas, name)
      schemas.find { |schema| schema[:name].to_s == name.to_s }
    end

    # The model picks a talent by its name in the list, so every talent is in the
    # list by name - only what it says, and what it takes, waits to be opened.
    it "offers the always talents in full and every other by name, summary only, at a fraction of the size", :aggregate_failures do
      expect(names(stage_one)).to include(:get_context, :read_attunement_guide, :remember)
      always.each { |talent| expect(schema_for(stage_one, talent[:name])).to eq(Familiar::Talents.function_schema(talent, user: user)) }
      indexed.each { |talent|
        entry = schema_for(stage_one, talent[:name])

        expect(entry[:description]).to start_with(talent[:summary])
        expect(entry[:parameters][:properties]).to be_empty
      }
      expect(JSON.generate(stage_one).bytesize).to be < JSON.generate(described_class.everything(user: user)).bytesize / 3
    end

    # A request names the thing ("the TV", "Whisper's nap"), and the talent that
    # reaches it only says "automations" - so the person's own ones are listed
    # by name on the entry, and stay on it once it's opened.
    it "lists the person's own automations on the talents that reach them" do
      Spell.create!(user: user, name: "HASS TV", attunement: "sigil(\"Action\" TAB String)::String",
        code: "// noop", enabled: true, familiar_enabled: true)
      Spell.create!(user: user, name: "Good Morning", attunement: "good-morning",
        code: "// noop", enabled: true, familiar_enabled: true)

      expect(schema_for(stage_one, :cast_spell)[:description]).to include("Theirs:", "HASS TV", "Good Morning")

      opened = described_class.schemas(user: user, loaded: [:cast_spell])
      expect(schema_for(opened, :cast_spell)[:description]).to include("HASS TV")
    end

    it "swaps an opened talent's summary for its full schema, in the same place" do
      talent = indexed.first
      opened = described_class.schemas(user: user, loaded: [talent[:name]])

      expect(names(opened)).to eq(names(stage_one))
      expect(schema_for(opened, talent[:name])).to eq(Familiar::Talents.function_schema(talent, user: user))
    end
  end

  describe ".opening?" do
    # A call carrying arguments is the talent being used; an always talent
    # arrives in full and is never opened.
    it "is an argument-less call to an indexed talent not yet opened", :aggregate_failures do
      talent = described_class.indexed(user: user).first
      always = Familiar::Talents.offered(user: user).find { |t| Familiar::Talents.always?(t) }

      expect(described_class.opening?(talent[:name], {}, loaded: Set.new)).to be(true)
      expect(described_class.opening?(talent[:name], {}, loaded: Set[talent[:name]])).to be(false)
      expect(described_class.opening?(:get_context, {}, loaded: Set.new)).to be(false)
      expect(described_class.opening?(talent[:name], { "query" => "x" }, loaded: Set.new)).to be(false)
      expect(described_class.opening?(always[:name], {}, loaded: Set.new)).to be(false)
    end
  end

  describe "in a turn" do
    let!(:convo) {
      user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
    }
    let(:lookup) { { name: :search_lore, arguments: { "query" => "camping" } } }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
    end

    def run(rounds, metadata: {})
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "what have you kept about camping",
        metadata: metadata
      )
      client = FakeFamiliarClient.new(rounds)
      Familiar::Oracle::Turn.run!(message, client: client)
      client
    end

    let(:pick) { { name: :search_lore, arguments: {} } }

    it "opens a picked talent without running it, and offers it in full to the end of the turn" do
      client = run([
        { tool_calls: [pick] },
        { tool_calls: [lookup] },
        { tool_calls: [{ name: :get_context, arguments: { "sections" => nil } }] },
        { text: "Nothing about camping yet." },
      ])

      offered = client.calls.map { |request| request.tools.find { |t| t[:name].to_s == "search_lore" } }
      expect(offered[0][:parameters][:properties]).to be_empty
      expect(offered[1..]).to all(eq(Familiar::Talents.function_schema(Familiar::Talents[:search_lore], user: user)))

      opened = client.calls[1].input.find { |item| item[:type] == :function_call_output }
      expect(JSON.parse(opened[:output])["how"]).to be_present
    end

    it "doesn't count a round that only opened talents toward the cap" do
      rounds = [{ tool_calls: [pick] }]
      rounds += Array.new(8) { { tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] } }
      client = run(rounds)

      # The opener, the capped rounds, and the closing round that is offered no
      # talents and only writes the reply.
      expect(client.calls.length).to eq(Familiar::Oracle::Turn::MAX_ROUNDS + 2)
      expect(client.calls.last.tools).to be_empty
    end

    # A pick has no arguments, so it must never reach the talent: "cancel my
    # timers" picking cancel_timer would otherwise run it with nothing to go on.
    it "never runs an acting talent on its pick" do
      expect(Familiar::Talents[:cancel_timer][:execute]).not_to receive(:call)
      client = run([{ tool_calls: [{ name: :cancel_timer, arguments: {} }] }, { text: "Which one?" }])

      expect(names(client.calls.last.tools)).to include(:cancel_timer)
      expect(convo.messages.where("metadata ? 'familiar_action'").count).to eq(0)
    end

    it "leaves a seed's named talents in full, with no index" do
      seed   = { "kind" => "familiar_invocation", "hidden" => true, "seed_talents" => %w[search_lore] }
      client = run([{ text: "ok" }], metadata: seed)

      expect(names(client.calls.first.tools)).to eq([:search_lore])
    end
  end
end
