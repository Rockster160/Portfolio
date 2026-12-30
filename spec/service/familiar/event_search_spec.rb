require "rails_helper"

RSpec.describe Familiar::EventSearch do
  # Familiar searching the whole ActionEvent log with the app's own query syntax,
  # rather than the name-fragment LIKE it used to be limited to.
  describe "searching" do
    let(:user)  { create(:user) }
    let(:other) { create(:user) }

    def event!(name, notes: nil, at: 1.hour.ago, owner: user)
      ActionEvent.create!(user: owner, name: name, notes: notes, timestamp: at)
    end

    describe ".call" do
      it "matches a bare word against the name OR the notes" do
        by_name  = event!("Strawberry Celsius")
        by_notes = event!("PrintStart", notes: "Wall_mount_phone_holder_v2")
        event!("Coffee")

        found = described_class.call(user: user, query: "phone")
        expect(found[:events]).to contain_exactly(by_notes)

        found = described_class.call(user: user, query: "celsius")
        expect(found[:events]).to contain_exactly(by_name)
      end

      it "honours field filters and exact matches" do
        exact = event!("PrintFailed", notes: "vase")
        event!("PrintFinish", notes: "vase")

        found = described_class.call(user: user, query: "name::PrintFailed")
        expect(found[:events]).to contain_exactly(exact)
      end

      it "counts the events whose logged details carry a word" do
        won = event!("Game", notes: "Yro")
        won.update!(data: { winners: ["Whit"], players: { "Whit" => 9, "Al" => 3 } })
        lost = event!("Game", notes: "Catan")
        lost.update!(data: { winners: ["Al"], players: { "Whit" => 2, "Al" => 8 } })

        found = described_class.call(user: user, query: "name::Game data:winners:Whit")
        expect(found[:events]).to contain_exactly(won)
        expect(found[:total]).to eq(1)
      end

      it "honours negation and combines terms" do
        kept = event!("PrintFinish", notes: "phone holder")
        event!("PrintFinish", notes: "vase")

        found = described_class.call(user: user, query: "name::PrintFinish -notes:vase")
        expect(found[:events]).to contain_exactly(kept)
      end

      it "honours a timestamp bound inside the query" do
        old   = event!("Coffee", at: 40.days.ago)
        fresh = event!("Coffee", at: 2.days.ago)

        found = described_class.call(user: user, query: "Coffee timestamp>#{10.days.ago.to_date.iso8601}", days: 90)
        expect(found[:events]).to contain_exactly(fresh)
        expect(found[:events]).not_to include(old)
      end

      # `timestamp:today` is what the model reaches for and the parser has no
      # word for: the term produced no SQL and vanished, leaving a broader
      # question answered in silence. Resolved in the PERSON's zone — Time.zone
      # is UTC and their day starts six hours later, so the two calendars
      # disagree all evening.
      it "resolves today and yesterday against the person's own calendar" do
        zone     = ActiveSupport::TimeZone[user.timezone.to_s]
        this_one = event!("Celsius", at: Time.current.in_time_zone(zone).change(hour: 10))
        event!("Celsius", at: Time.current.in_time_zone(zone).change(hour: 10) - 1.day)

        expect(described_class.call(user: user, query: "celsius timestamp:today")[:events]).to contain_exactly(this_one)
        expect(described_class.call(user: user, query: "celsius timestamp:yesterday")[:total]).to eq(1)
        expect(described_class.call(user: user, query: "celsius")[:total]).to eq(2)
      end

      # A timestamp bound in the query replaces the `days` window rather than
      # being ANDed with it, which would exclude the whole month being asked about.
      it "lets a timestamp bound in the query outrank the days window" do
        july = event!("Strawberry Celsius", at: 45.days.ago)
        recent = event!("Strawberry Celsius", at: 2.days.ago)
        from = 60.days.ago.to_date.iso8601
        to   = 20.days.ago.to_date.iso8601

        found = described_class.call(user: user, query: "celsius timestamp>#{from} timestamp<#{to}")

        expect(found[:events]).to contain_exactly(july)
        expect(found[:events]).not_to include(recent)

        found = described_class.call(user: user, query: "celsius timestamp<#{to}")
        expect(found[:events]).to contain_exactly(july)
      end

      # `timestamp:>x` reads as one unknown `:>` operator and gets dropped, so the
      # bound silently stops applying. Accept the spelling instead of answering a
      # bounded question with unbounded results.
      it "accepts a colon before a comparison operator" do
        old   = event!("Coffee", at: 40.days.ago)
        fresh = event!("Coffee", at: 2.days.ago)

        found = described_class.call(user: user, query: "Coffee timestamp:>#{10.days.ago.to_date.iso8601}", days: 90)
        expect(found[:events]).to contain_exactly(fresh)
        expect(found[:events]).not_to include(old)
      end

      it "lists the most recent when no query is given" do
        older = event!("Coffee", at: 3.hours.ago)
        newer = event!("Water", at: 1.minute.ago)

        found = described_class.call(user: user)
        expect(found[:events]).to eq([newer, older])
      end

      # `query` rebuilds its SQL from `unscoped`, so ownership has to be
      # re-applied after it or a search reaches the whole household's log.
      it "never reaches another person's events" do
        mine = event!("Coffee")
        event!("Coffee", owner: other)

        found = described_class.call(user: user, query: "Coffee")
        expect(found[:events]).to contain_exactly(mine)
      end

      it "bounds the window by days and reports the full total behind the limit" do
        event!("Coffee", at: 40.days.ago)
        2.times { event!("Coffee", at: 1.day.ago) }

        found = described_class.call(user: user, query: "Coffee", days: 14, limit: 1)
        expect(found[:events].length).to eq(1)
        expect(found[:total]).to eq(2)
      end

      it "sums every logged number across all matches, only where an event carries it" do
        drink = { Caffeine: 200, Calories: 10 }
        ActionEvent.create!(user: user, name: "Drink", notes: "Celsius", data: drink, timestamp: 3.hours.ago)
        ActionEvent.create!(user: user, name: "Drink", notes: "Celsius", data: drink, timestamp: 2.hours.ago)
        ActionEvent.create!(user: user, name: "Food", data: { Caffeine: "19", Calories: "" }, timestamp: 1.hour.ago)
        ActionEvent.create!(user: user, name: "Deploy", data: { event_id: 99, start_time: 5 }, timestamp: 1.hour.ago)

        found = described_class.call(user: user, limit: 1)
        expect(found[:events].length).to eq(1)
        expect(found[:sums]).to eq("Caffeine" => 419, "Calories" => 20)
      end

      it "counts every match by what it was, most often first, past the rows shown" do
        3.times { event!("Drink", notes: "Sunkist Zero") }
        2.times { event!("Drink", notes: "Celsius Kiwi Guava") }
        event!("Drink")

        found = described_class.call(user: user, query: "name::Drink", limit: 1)
        expect(found[:usual].to_a).to eq([["Sunkist Zero", 3], ["Celsius Kiwi Guava", 2], ["Drink", 1]])
      end

      it "narrows to specific event names when the caller already knows them" do
        start = event!("PrintStart", notes: "vase")
        event!("Coffee")

        found = described_class.call(user: user, names: [:PrintStart])
        expect(found[:events]).to contain_exactly(start)
      end

      it "falls back to a plain match rather than failing on an unparseable query" do
        hit = event!("Coffee")

        expect(described_class.call(user: user, query: "Coffee ((")[:events]).to include(hit)
      end
    end

    describe ".rows" do
      it "leads with the id delete_event and edit_event take, and carries the logged numbers", :aggregate_failures do
        event = event!("Drink", notes: "Celsius Peach Vibe", at: Time.zone.parse("2026-08-05 14:42:00"))
        event.update!(data: { Caffeine: 200, Calories: "10" })
        bare = event!("Coffee")

        row, bare_row = described_class.rows([event, bare], user)
        expect(row).to start_with("##{event.id} · Drink (Celsius Peach Vibe) · ")
        expect(row).to include("8/5")
        expect(row).to end_with(" · Caffeine 200, Calories 10")
        expect(bare_row).to include("· Coffee ·")
      end

      it "leaves out blanks and structure that nobody totals" do
        event = event!("departed", notes: "Lehi")
        event.update!(
          data: {
            phone:    { lat: 40.4, lng: -111.9 },
            Caffeine: "",
            sha:      "f9448ff91f54d1499496fc8fa79a3ec0265c27f4",
            status:   "success",
          },
        )

        expect(described_class.data_phrase(event)).to eq("status success")
      end

      it "shows a meal's items with their calories, since an edit sends them back whole" do
        event = event!("Food", notes: "Rice Pilaf ⅓, Salmon")
        event.update!(data: { Items: { "Salmon" => 300, "Rice Pilaf ⅓" => 250 }, Calories: 550 })

        expect(described_class.data_phrase(event)).to eq("Items: (Salmon 300, Rice Pilaf ⅓ 250), Calories 550")
      end

      it "shows a few logged words as a list after their key" do
        event = event!("Game", notes: "Yro")
        event.update!(data: { winners: ["Whit", "Alex"], players: { "Whit" => 40, "Alex" => 40 } })

        expect(described_class.data_phrase(event)).to eq("winners: Whit, Alex, players: (Whit 40, Alex 40)")
      end
    end
  end

  # The familiar finds an event by scoped search (even one not logged through it), then
  # removes it as an execute-immediately + dispellable (Level 2) action.
  describe "search and delete together" do
    let(:user)   { create(:user) }
    let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
    let(:msg)    { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
    end

    def build(markers)
      Familiar::ProposalBuilder.create(user: user, message: msg, markers: markers)
    end

    def search(payload)
      Familiar::Oracle::Turn.resolve_talent(
        Familiar::Talents[:search_events],
        { call_id: "call_1", name: :search_events, arguments: payload },
        user: user, conversation: convo,
      )
    end

    it "search_events hands the matching events, with ids, back in the same turn" do
      ActionEvent.create!(user: user, name: "Strawberry Celsius", timestamp: 2.days.ago)
      ActionEvent.create!(user: user, name: "Coffee", timestamp: 1.day.ago)

      result = search(query: "celsius")

      expect(result[:status]).to eq(:answered)
      expect(result[:events].join("\n")).to include("Strawberry Celsius")
      expect(result[:events].join("\n")).not_to include("Coffee")
      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
    end

    it "delete_event by id is Level 2 - removes immediately, dispellable, and restores on dispel" do
      ev = ActionEvent.create!(user: user, name: "Strawberry Celsius", notes: "oops", timestamp: 2.days.ago)

      result = build([{ talent_name: :delete_event, payload: { id: ev.id }, span: [0, 0] }])
      btn = result[:action].buttons.first

      expect(btn["status"]).to eq("executed")   # fired immediately
      expect(btn["dispellable"]).to be(true)        # pre-checked, uncheck-to-dispel
      expect(ActionEvent.where(id: ev.id)).not_to exist

      Familiar::ProposalExecutor.dispel!(result[:action].id, btn["id"])
      expect(ActionEvent.where(user: user, name: "Strawberry Celsius")).to exist # restored
    end
  end
end
