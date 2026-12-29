RSpec.describe Arcana::Runes::AgendaItem do
  let(:user) { create(:user) }
  let(:agenda) { create(:agenda, user: user) }
  let(:item) {
    create(
      :agenda_item, agenda: agenda, kind: "task",
      name: "Doctor", start_at: 1.hour.from_now, location: "123 Main St"
    )
  }
  let(:execute) { ::Arcana.cast(user, code, input_data) }
  let(:input_data) { { id: item.id } }
  let(:ctx) { execute.ctx }

  describe "#update! with metadata content block" do
    let(:code) {
      <<~ARCANA
        *evt = Universal.input_data()::Hash
        meta = Hash.new({
          k1 = Keyval.new("travel_minutes", 25)::Keyval
          k2 = Keyval.new("travel_location", "123 Main St")::Keyval
        })::Hash
        updated = AgendaItem.update!(evt, {
          m = AgendaItemData.metadata(meta)::Hash
        })::AgendaItem
      ARCANA
    }

    it "persists the metadata hash on the AgendaItem" do
      expect_successful_arcana
      expect(item.reload.metadata).to eq(
        "travel_minutes"  => 25,
        "travel_location" => "123 Main St",
      )
    end
  end

  describe "AgendaItem.metadata getter" do
    before { item.update!(metadata: { travel_minutes: 9 }) }

    let(:code) {
      <<~'ARCANA'
        *evt = Universal.input_data()::Hash
        meta = evt.get("metadata")::Hash
        mins = meta.get("travel_minutes")::Numeric
        out = Universal.ping("#{mins}")::String
      ARCANA
    }

    it "exposes metadata in the serialized hash that arrives via invocation" do
      input_data.merge!(item.reload.serialize)
      expect_successful_arcana
      expect(ctx.dig(:vars, :mins, :value)).to eq(9)
    end
  end

  describe "#update! with arrive_early_minutes" do
    let(:code) {
      <<~ARCANA
        *evt = Universal.input_data()::Hash
        updated = AgendaItem.update!(evt, {
          a = AgendaItemData.arrive_early_minutes(15)::Hash
        })::AgendaItem
      ARCANA
    }

    it "persists arrive_early_minutes on the AgendaItem" do
      expect_successful_arcana
      expect(item.reload.arrive_early_minutes).to eq(15)
    end
  end

  describe "on a calendar they can only see" do
    let(:viewer) { create(:user) }
    let(:execute) { ::Arcana.cast(viewer, code, input_data) }
    let(:code) {
      <<~ARCANA
        *evt = Universal.input_data()::AgendaItem
        renamed = evt.update!({
          n = AgendaItemData.name("Cancelled")::Hash
        })::AgendaItem
        meta = Hash.new({
          k1 = Keyval.new("travel_minutes", 25)::Keyval
        })::Hash
        timed = evt.update!({
          m = AgendaItemData.metadata(meta)::Hash
        })::AgendaItem
        done = evt.complete()::Boolean
        gone = evt.destroy()::Boolean
      ARCANA
    }

    before { AgendaShare.create!(agenda: agenda, user: viewer, permission: :viewer) }

    it "changes nothing but the metadata" do
      expect_successful_arcana
      expect(item.reload).to have_attributes(
        name: "Doctor", completed_at: nil, metadata: { "travel_minutes" => 25 },
      )
      expect(ctx.dig(:vars, :done, :value)).to be(false)
      expect(ctx.dig(:vars, :gone, :value)).to be(false)
    end
  end

  describe "AgendaItem.travelable?" do
    let(:code) {
      <<~ARCANA
        evt = Universal.input_data()::AgendaItem
        drivable = evt.travelable?()::Boolean
      ARCANA
    }

    it "is true for a place and false for a meeting link or no location" do
      expect_successful_arcana
      expect(ctx.dig(:vars, :drivable, :value)).to be(true)

      item.update!(location: "https://oli.vi/LJMktEaS")
      expect(::Arcana.cast(user, code, input_data).ctx.dig(:vars, :drivable, :value)).to be(false)

      item.update!(location: nil)
      expect(::Arcana.cast(user, code, input_data).ctx.dig(:vars, :drivable, :value)).to be(false)
    end
  end

  describe "travel by" do
    let(:code) {
      <<~ARCANA
        evt = Universal.input_data()::AgendaItem
        updated = AgendaItem.update!(evt, {
          t = AgendaItemData.travel_by("walk")::Hash
        })::AgendaItem
        chosen = updated.travel_by()::String
        mode = updated.travel_mode()::String
        drivable = updated.travelable?()::Boolean
      ARCANA
    }

    it "sets the choice, and reads it back folded with the note lines" do
      expect_successful_arcana
      expect(item.reload.travel_by).to eq("walk")
      expect(ctx.dig(:vars, :chosen, :value)).to eq("walk")
      expect(ctx.dig(:vars, :mode, :value)).to eq("walk")
      expect(ctx.dig(:vars, :drivable, :value)).to be(true)

      item.update!(notes: "nonav")
      after_nonav = ::Arcana.cast(user, code, input_data).ctx
      expect(after_nonav.dig(:vars, :mode, :value)).to eq("none")
      expect(after_nonav.dig(:vars, :drivable, :value)).to be(false)
    end
  end

  describe "AgendaItem.arrive_early_minutes getter" do
    before { item.update!(arrive_early_minutes: 7) }

    let(:code) {
      <<~'ARCANA'
        *evt = Universal.input_data()::Hash
        mins = evt.get("arrive_early_minutes")::Numeric
        out = Universal.ping("#{mins}")::String
      ARCANA
    }

    it "exposes arrive_early_minutes in the serialized hash that arrives via invocation" do
      input_data.merge!(item.reload.serialize)
      expect_successful_arcana
      expect(ctx.dig(:vars, :mins, :value)).to eq(7)
    end
  end

  describe "#update! metadata merge" do
    before do
      allow(::AgendaTravelChainSyncWorker).to receive(:perform_async)
      allow(::Arcana).to receive(:invoke)
    end

    let(:item) {
      create(:agenda_item,
        agenda:   agenda,
        kind:     :event,
        start_at: Time.zone.local(2026, 7, 3, 14, 0),
        end_at:   Time.zone.local(2026, 7, 3, 15, 0),
        location: "Somewhere",
        metadata: {
          "travel"       => {
            "travel_minutes"       => 25,
            "chain_predecessor_id" => 42,
            "leave_at"             => 111_111,
          },
          "other_writer" => { "flag" => true },
        })
    }

    def run_arcana(code, item_id: item.id)
      ::Arcana.cast(user, code, { id: item_id })
    end

    it "deep-merges a nested metadata write instead of replacing" do
      code = <<~'ARCANA'
        *input = Universal.input_data()::Hash
        itemId = input.get("id")::Numeric
        idHash = Hash.new({
          i1 = Keyval.new("id", itemId)::Keyval
        })::Hash
        evt = Universal.ref(idHash)::AgendaItem
        travelKeys = Hash.new({
          tk1 = Keyval.new("travel_minutes", 23)::Keyval
        })::Hash
        travelEntry = Hash.new({
          te1 = Keyval.new("travel", travelKeys)::Keyval
        })::Hash
        updated = evt.update!({
          mu = AgendaItemData.metadata(travelEntry)::Hash
        })::AgendaItem
      ARCANA
      run_arcana(code)
      item.reload

      travel = item.metadata.fetch("travel")
      expect(travel["travel_minutes"]).to eq(23)
      expect(travel["chain_predecessor_id"]).to eq(42)
      expect(travel["leave_at"]).to eq(111_111)
      expect(item.metadata.fetch("other_writer")).to eq("flag" => true)
    end

    it "preserves unrelated top-level keys when writing a top-level key" do
      code = <<~'ARCANA'
        *input = Universal.input_data()::Hash
        itemId = input.get("id")::Numeric
        idHash = Hash.new({
          i1 = Keyval.new("id", itemId)::Keyval
        })::Hash
        evt = Universal.ref(idHash)::AgendaItem
        topKeys = Hash.new({
          tk1 = Keyval.new("legacy_travel_minutes", 23)::Keyval
        })::Hash
        updated = evt.update!({
          mu = AgendaItemData.metadata(topKeys)::Hash
        })::AgendaItem
      ARCANA
      run_arcana(code)
      item.reload

      expect(item.metadata["legacy_travel_minutes"]).to eq(23)
      expect(item.metadata.dig("travel", "chain_predecessor_id")).to eq(42)
      expect(item.metadata.dig("other_writer", "flag")).to be true
    end
  end
end
