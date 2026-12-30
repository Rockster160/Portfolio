require "rails_helper"

RSpec.describe "Familiar chore talents" do
  let(:user)       { create(:user) }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }

  before { user.update!(chore_household_id: household.id) }

  def ctx = Familiar::TalentContext.new(user)

  # Confirm then execute, the way a turn resolves a call.
  def run(talent_name, payload)
    talent   = Familiar::Talents[talent_name]
    resolved = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])
    [talent[:execute].call(resolved, ctx), resolved, talent]
  end

  describe "create_chore" do
    describe Familiar::ChoreScheduleParser do
      it "parses common recurrence phrasings into the chore hash shape" do
        expect(described_class.parse("daily")).to eq("freq" => "daily")
        expect(described_class.parse("every weekday")).to eq("freq" => "weekdays")
        expect(described_class.parse("every 3 days")).to eq("freq" => "custom", "interval" => 3, "unit" => "day")
        expect(described_class.parse("every Sunday")).to eq("freq" => "weekly", "by_day" => %w[sun])
        expect(described_class.parse("mondays and wednesdays")).to eq("freq" => "weekly", "by_day" => %w[mon wed])
        expect(described_class.parse("monthly on the 1st")).to eq("freq" => "monthly", "by_month_day" => [1])
        expect(described_class.parse("yearly")).to eq("freq" => "yearly")
      end

      it "returns nil for blank / one-off, and never an empty-by_day weekly" do
        expect(described_class.parse("")).to be_nil
        expect(described_class.parse("one-off")).to be_nil
        weekly = described_class.parse("weekly", on: Date.new(2026, 7, 28)) # a Tuesday
        expect(weekly).to eq("freq" => "weekly", "by_day" => %w[tue])
      end
    end

    describe Familiar::PebbleGuide do
      it "guesses a non-zero reward by effort" do
        expect(described_class.guess("Deep clean the garage")).to eq(10)
        expect(described_class.guess("Drink water")).to eq(1)
        expect(described_class.guess("Tidy the entryway")).to eq(3)
      end
    end

    it "creates a scheduled chore through the proper flow with icon + reward + recurrence" do
      result, = run(:create_chore, { name: "Water the ficus", schedule: "every Sunday" })
      chore = Chore.find(result[:chore_id])

      expect(chore.recurrence).to eq("freq" => "weekly", "by_day" => %w[sun])
      expect(chore.reward_pebbles).to be > 0            # guessed, never 0
      expect(chore.icon).to be_present                  # never blank
      expect(chore.created_by_user).to eq(user)
      expect(chore.chore_household).to eq(household)
    end

    it "honors an explicit reward and one-off (no recurrence)" do
      result, = run(:create_chore, { name: "Return the ladder", reward: 5, one_off: "true" })
      chore = Chore.find(result[:chore_id])

      expect(chore.reward_pebbles).to eq(5)
      expect(chore.one_off).to be(true)
      expect(chore.scheduled?).to be(false)
    end

    it "nests a chore under a parent" do
      parent = household.chores.create!(created_by_user: user, name: "Kitchen")
      result, = run(:create_chore, { name: "Wipe counters", parent: "Kitchen" })
      chore = Chore.find(result[:chore_id])

      expect(chore.parent_chore_id).to eq(parent.id)
    end

    it "wires an after-chore dependency" do
      laundry = household.chores.create!(created_by_user: user, name: "Laundry")
      _result, resolved, = run(:create_chore, { name: "Fold laundry", after: "Laundry" })

      expect(resolved[:recurrence]).to include("freq" => "after_chore", "anchor_chore_id" => laundry.id)
    end

    it "surfaces the non-standard customizations on the row label" do
      _result, resolved, talent = run(:create_chore, { name: "Water the ficus", schedule: "every Sunday", reward: 2 })
      label = talent[:label].call(resolved, ctx)

      expect(label[:title]).to eq("Water the ficus")
      expect(label[:sub]).to include("every Sunday").and include("2p")
    end
  end

  # A note is part of a completion's identity, so batches that differ only by
  # note must not collapse into one.
  describe "a note on a completion" do
    let!(:chore) { FactoryBot.create(:chore, name: "8oz Water", created_by_user: user) }
    let!(:convo) {
      user.conversations.create!(
        mode: :familiar, name: "Familiar", last_message_at: Time.current, familiar_theme: "byte",
      )
    }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
    end

    def turn(rounds)
      inbound = convo.messages.create!(
        user: user, direction: :outbound, state: :sent,
        body: "Log 2 water as Hint Raspberry and then 3 water without a note",
      )
      Familiar::Oracle::Turn.run!(inbound, client: FakeFamiliarClient.new(rounds))
    end

    it "shows the note on the row before it's confirmed, and nothing without one", :aggregate_failures do
      label = Familiar::Talents[:complete_chore][:label]

      noted = label.call({ chore: "Dishes", note: "used the good soap" }, ctx)
      expect(noted[:title]).to eq("Dishes")
      expect(noted[:sub]).to include("used the good soap")
      expect(label.call({ chore: "Dishes" }, ctx)[:sub]).to be_nil
    end

    it "keeps the two note-differing batches distinct: 2 noted + 3 un-noted" do
      turn([
        { tool_calls: [{ name: :complete_chore, arguments: { "chore" => "8oz Water", "count" => 2, "note" => "Hint Raspberry" } }] },
        { tool_calls: [{ name: :complete_chore, arguments: { "chore" => "8oz Water", "count" => 3 } }] },
        { text: "Both batches are in." },
      ])

      completions = chore.chore_completions
      expect(completions.count).to eq(5)
      expect(completions.where(note: "Hint Raspberry").count).to eq(2)
      expect(completions.where(note: [nil, ""]).count).to eq(3)
    end

    it "reads a time of \"now\" as no time at all" do
      turn([
        { tool_calls: [{ name: :complete_chore, arguments: { "chore" => "8oz Water", "at" => "now" } }] },
        { text: "Logged." },
      ])

      expect(chore.chore_completions.count).to eq(1)
      expect(chore.chore_completions.first.completed_at).to be_within(1.minute).of(Time.current)
    end

    it "still count-merges identical (same-note) repeats in one round" do
      captured = nil
      allow(Familiar::ProposalBuilder).to receive(:create) { |args|
        captured = args[:markers]
        { action: nil, auto_ran: true, forms: [] }
      }

      turn([
        {
          tool_calls: [
            { name: :complete_chore, call_id: "a", arguments: { "chore" => "8oz Water" } },
            { name: :complete_chore, call_id: "b", arguments: { "chore" => "8oz Water" } },
          ],
        },
        { text: "Two waters." },
      ])

      # Two identical calls survive as markers; ProposalBuilder collapses them into
      # one count-2 row (unchanged behavior).
      expect(captured.length).to eq(2)
    end
  end

  # A chore asked for now is a chore for now. `marked_due_at` is the "appears on
  # Today" stamp (ChoreSerializer#today_visible?).
  describe "a new chore due today" do
    let!(:convo)     { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
    let(:msg)        { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }
    let(:today)      { ChoreDay.current(user) }

    before { allow(MonitorChannel).to receive(:broadcast_to) }

    def create!(payload)
      Familiar::ProposalBuilder.create(
        user: user, message: msg,
        markers: [{ talent_name: :create_chore, payload: payload, span: [0, 0] }]
      )
      Chore.order(:id).last
    end

    it "stamps a one-off for today without being asked" do
      chore = create!(name: "Calibrate printer")

      expect(chore.marked_due_at).to be_present
      expect(ChoreDay.current(user, at: chore.marked_due_at)).to eq(today)
    end

    it "still takes an explicit day over the default" do
      chore = create!(name: "Calibrate printer", due: (today + 3).iso8601)

      expect(ChoreDay.current(user, at: chore.marked_due_at)).to eq(today + 3)
    end

    # A schedule IS the user saying otherwise, and the stamp overrides the
    # schedule for Today — so defaulting one would demand mowing on a Wednesday.
    it "leaves a scheduled chore to its schedule" do
      chore = create!(name: "Mow the lawn", schedule: "every Sunday")

      expect(chore.recurrence).to be_present
      expect(chore.marked_due_at).to be_nil
    end

    it "still lets a scheduled chore be pinned to a day when they ask" do
      chore = create!(name: "Mow the lawn", schedule: "every Sunday", due: today.iso8601)

      expect(ChoreDay.current(user, at: chore.marked_due_at)).to eq(today)
    end

    # A stamp only means backlog when it is from before today.
    describe "which list Familiar sees it on" do
      def buckets
        Familiar::Context.build(user, convo)
      end

      def chore!(marked_at:)
        household.chores.create!(
          created_by_user: user, name: "Calibrate printer", one_off: true, marked_due_at: marked_at,
        )
      end

      it "puts a chore stamped for today on the pending list as due today, not the backlog" do
        chore!(marked_at: ChoreDay.starts_at(today, user) + 1.hour)

        expect(buckets[:chores_pending_today].pluck(:name)).to include("Calibrate printer")
        expect(buckets[:chores_pending_today].first[:due_today]).to be(true)
        expect(buckets[:chores_overdue_backlog]).to be_empty
      end

      it "still calls a stamp from before today a carryover" do
        chore!(marked_at: ChoreDay.starts_at(today - 4, user))

        expect(buckets[:chores_pending_today]).to be_empty
        expect(buckets[:chores_overdue_backlog].pluck(:name)).to include("Calibrate printer")
      end

      # Pre-scheduling a one-off for a specific day shouldn't clutter today.
      it "keeps a stamp for a later day off both lists" do
        chore!(marked_at: ChoreDay.starts_at(today + 3, user))

        expect(buckets[:chores_pending_today]).to be_empty
        expect(buckets[:chores_overdue_backlog]).to be_empty
      end
    end
  end

  describe "who sees it, its notes, and the day it's due" do
    def created(payload) = Chore.find(run(:create_chore, payload).first[:chore_id])

    # An assigned chore is hidden from everyone else in the household.
    it "leaves a chore nobody was named for unassigned, so the household sees it" do
      expect(created(name: "Empty Car").assigned_to_user_id).to be_nil
      expect(created(name: "Bowling Bags", assignee: "me").assigned_to_user_id).to eq(user.id)
    end

    it "keeps notes on a new chore, and replaces or clears them on an edit" do
      chore = created(name: "Whisper Car Bag", notes: "leash, harness, water bottle")
      expect(chore.notes).to eq("leash, harness, water bottle")

      run(:edit_chore, { chore: "Whisper Car Bag", notes: "leash, harness, kibble" })
      expect(chore.reload.notes).to eq("leash, harness, kibble")
      run(:edit_chore, { chore: "Whisper Car Bag", notes: "none" })
      expect(chore.reload.notes).to be_nil
    end

    it "sets how many times a day a chore is done, on a new chore and on an edit" do
      expect(created(name: "Water Plants").target_count).to eq(1)
      chore = created(name: "Apply to Jobs", times_a_day: 5)
      expect(chore.target_count).to eq(5)

      run(:edit_chore, { chore: "Apply to Jobs", times_a_day: 3 })
      expect(chore.reload.target_count).to eq(3)
      expect { run(:edit_chore, { chore: "Apply to Jobs", times_a_day: 100 }) }.to raise_error(/1 to 99/)
    end

    # The chore day runs 4am to 4am, so at 12:40 AM Saturday it is still
    # Friday's, and "tomorrow" is the Saturday they wake up into.
    it "counts 'tomorrow' from the chore day, not the calendar" do
      travel_to(Time.find_zone("America/Denver").local(2026, 10, 24, 0, 40)) {
        chore = created(name: "Bowling Bags", due: "tomorrow")
        expect(ChoreDay.current(user, at: chore.marked_due_at)).to eq(Date.new(2026, 10, 24))
      }
    end

    it "marks an existing chore due on a day and leaves its schedule alone" do
      chore = household.chores.create!(
        created_by_user: user, name: "Trim Kitty Nails",
        recurrence: { "freq" => "relative", "unit" => "week", "interval" => 2 }
      )
      today = ChoreDay.current(user)

      run(:edit_chore, { chore: "Trim Kitty Nails", due: "tomorrow" })
      chore.reload
      expect(ChoreDay.current(user, at: chore.marked_due_at)).to eq(today + 1)
      expect(chore.recurrence).to eq("freq" => "relative", "unit" => "week", "interval" => 2)
    end

    it "stops a chore repeating when the schedule is taken off, and refuses one it can't read" do
      chore = created(name: "Feed Fish", schedule: "every Friday", due: "friday")

      run(:edit_chore, { chore: "Feed Fish", schedule: "none", due: "friday" })
      chore.reload
      expect(chore.scheduled?).to be(false)
      expect(chore.one_off).to be(true)
      unreadable = { chore: "Feed Fish", schedule: "whenever it feels right" }
      expect { run(:edit_chore, unreadable) }.to raise_error(/couldn't read/)
    end

    it "shows a due day on the card as the day, not the 4am its chore day starts at" do
      travel_to(Time.find_zone("America/Denver").local(2026, 12, 30, 13, 21)) {
        talent = Familiar::Talents[:create_chore]
        payload = { name: "Feed Fish", due: "friday" }
        label = talent[:label].call(payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
        expect(label[:sub]).to include("due this Friday")
        expect(label[:sub]).not_to include("4am")

        timed = { name: "Feed Fish", due: "2027-01-01T16:00" }
        label = talent[:label].call(timed.merge(talent[:confirm].call(timed, ctx)[:resolved]), ctx)
        expect(label[:sub]).to include("4pm")
      }
    end

    it "puts a chore on the calendar, new or edited, and a dispel takes it back off" do
      allow(ChoreAgendaSyncWorker).to receive(:perform_async)
      expect(created(name: "Mop", show_on_agenda: "true").show_on_agenda).to be(true)
      chore = created(name: "Sweep")
      expect(chore.show_on_agenda).to be(false)

      Interaction.start(user, source: :familiar) {
        run(:edit_chore, { chore: "Sweep", show_on_agenda: "true" })
      }
      expect(chore.reload.show_on_agenda).to be(true)

      Dispel.call(user)
      expect(chore.reload.show_on_agenda).to be(false)
    end
  end

  describe "edit_chore_calendar" do
    let!(:ours) { create(:agenda, user: user, name: "Ours", color: "#be38f3") }

    before { allow(ChoreAgendaSyncWorker).to receive(:perform_async) }

    it "makes it the Household calendar and colors its chores, and a dispel puts both back" do
      Interaction.start(user, source: :familiar) {
        run(:edit_chore_calendar, { calendar: "Ours", household: "true", chore_color: "#22AA44" })
      }
      expect(household.reload.agenda).to eq(ours)
      expect(ours.reload.chore_color).to eq("#22aa44")

      Dispel.call(user)
      expect(household.reload.agenda).to be_nil
      expect(ours.reload.chore_color).to be_nil
    end

    it "puts chores back in the calendar's color, and reads an empty 'none' as no change" do
      ours.update!(chore_color: "#22aa44")
      expect {
        run(:edit_chore_calendar, { calendar: "Ours", chore_color: "none" })
      }.to raise_error(/nothing to change/)

      run(:edit_chore_calendar, { calendar: "Ours", chore_color: "calendar" })
      expect(ours.reload.chore_color).to be_nil
    end

    it "takes only a hex color, on a calendar of their own" do
      expect {
        run(:edit_chore_calendar, { calendar: "Ours", chore_color: "green" })
      }.to raise_error(/hex color/)

      partner = create(:user)
      shared = create(:agenda, user: partner, name: "Theirs")
      AgendaShare.create!(agenda: shared, user: user, permission: :editor)
      expect {
        run(:edit_chore_calendar, { calendar: "Theirs", household: "true" })
      }.to raise_error(/someone else/)
    end
  end

  describe "priority" do
    describe "create_chore" do
      it "sets the priority asked for (on the label too), defaults to normal, and rejects a non-level" do
        result, resolved, talent = run(:create_chore, { name: "Fix the roof leak", priority: "critical" })
        expect(Chore.find(result[:chore_id]).priority).to eq("critical")
        expect(talent[:label].call(resolved, ctx)[:sub]).to include("critical")

        result, = run(:create_chore, { name: "Water the ficus" })
        expect(Chore.find(result[:chore_id]).priority).to eq("normal")

        expect { run(:create_chore, { name: "Fix the roof", priority: "urgent" }) }.to raise_error(
          /unknown priority/,
        )
      end
    end

    describe "edit_chore" do
      let!(:chore) { create(:chore, created_by_user: user, name: "Litter Box", priority: :normal) }

      it "moves an existing chore's priority, normalizing casing" do
        run(:edit_chore, { chore: "Litter Box", priority: "high" })
        expect(chore.reload.priority).to eq("high")

        run(:edit_chore, { chore: "Litter Box", priority: "  Critical " })
        expect(chore.reload.priority).to eq("critical")
      end

      it "rejects an unknown level" do
        expect { run(:edit_chore, { chore: "Litter Box", priority: "asap" }) }.to raise_error(
          /unknown priority/,
        )
        expect(chore.reload.priority).to eq("normal")
      end

      it "leaves priority alone when the edit is about something else" do
        chore.update!(priority: :high)
        run(:edit_chore, { chore: "Litter Box", name: "Litter Box Scoop" })

        expect(chore.reload.name).to eq("Litter Box Scoop")
        expect(chore.priority).to eq("high")
      end

      it "bumps it until it's next done, apart from its own priority", :aggregate_failures do
        run(:edit_chore, { chore: "Litter Box", bump_priority: "high" })
        expect(chore.reload).to have_attributes(priority: "normal", effective_priority: "high")

        run(:edit_chore, { chore: "Litter Box", bump_priority: "none" })
        expect(chore.reload.priority_bump).to be_nil

        expect { run(:edit_chore, { chore: "Litter Box", bump_priority: "asap" }) }.to raise_error(
          /unknown bump/,
        )
      end

      it "sets, half-changes and clears an escalation and a skip rule", :aggregate_failures do
        run(
          :edit_chore,
          { chore: "Litter Box", escalate_after_days: 7, escalate_to: "high", skip_if_done_within_days: 1 },
        )
        expect(chore.reload).to have_attributes(
          escalate_after_days:      7,
          escalate_to:              "high",
          skip_if_done_within_days: 1,
        )

        run(:edit_chore, { chore: "Litter Box", escalate_to: "critical" })
        expect(chore.reload).to have_attributes(escalate_after_days: 7, escalate_to: "critical")

        run(:edit_chore, { chore: "Litter Box", escalate_after_days: 0, skip_if_done_within_days: 0 })
        expect(chore.reload).to have_attributes(
          escalate_after_days:      nil,
          escalate_to:              nil,
          skip_if_done_within_days: nil,
        )

        expect { run(:edit_chore, { chore: "Litter Box", escalate_after_days: 3 }) }.to raise_error(
          /both/,
        )
      end

      it "takes a bump back off on a dispel" do
        Interaction.start(user, source: :familiar) {
          run(:edit_chore, { chore: "Litter Box", bump_priority: "critical" })
        }

        Dispel.call(user)
        expect(chore.reload.priority_bump).to be_nil
      end

      it "puts the prior priority back on a dispel" do
        Interaction.start(user, source: :familiar) {
          run(:edit_chore, { chore: "Litter Box", priority: "none" })
        }

        Dispel.call(user)
        expect(chore.reload.priority).to eq("normal")
      end
    end

    describe "dispel" do
      let!(:chore) { create(:chore, created_by_user: user, name: "Litter Box", priority: :normal) }

      def did(name, payload)
        Interaction.start(user, source: :familiar) { run(name, payload).first }
      end

      it "deletes a chore it made, and a recast brings it back with its id", :aggregate_failures do
        made = Chore.find(did(:create_chore, { name: "Fix the roof leak" })[:chore_id])

        expect(Dispel.call(user)).to start_with("Reverted")
        expect(Chore.unscoped.exists?(made.id)).to be(false)

        Dispel.recast(user)
        expect(made.reload.archived_at).to be_nil
      end

      it "won't delete one done since, until that is dispelled first", :aggregate_failures do
        made = Chore.find(did(:create_chore, { name: "Fix the roof leak" })[:chore_id])
        creating = Interaction.where(user: user).order(:id).last
        Interaction.start(user, source: :app) { ChoreCompleter.new(made, user).call }

        dispel_the_add = -> { Dispel.revert!(creating) }
        expect(dispel_the_add).to raise_error(Dispel::Blocked, /has a chore completion added since/)
        expect(made.reload.archived_at).to be_nil

        Dispel.call(user)
        expect(Dispel.call(user)).to start_with("Reverted")
        expect(Chore.unscoped.exists?(made.id)).to be(false)
      end

      it "brings an archived chore's sub-chores back with it, and archives them again on a recast",
        :aggregate_failures do
        sub = create(
          :chore,
          created_by_user: user,
          name:            "Gutters",
          one_off:         true,
          parent_chore:    chore,
        )
        did(:edit_chore, { chore: "Litter Box", disabled: "true" })
        expect(sub.reload.archived_at).to be_present

        Dispel.call(user)
        expect([chore.reload.archived_at, sub.reload.archived_at]).to eq([nil, nil])

        expect(Dispel.recast(user)).not_to include("Kept")
        expect([chore.reload, sub.reload].map(&:archived_at)).to all(be_present)
      end
    end

    it "surfaces a non-default priority on the chore's context row, and omits an ordinary one" do
      critical = create(:chore, created_by_user: user, priority: :critical)
      ordinary = create(:chore, created_by_user: user, priority: :normal)

      expect(Familiar::Context.send(:slim_chore, critical)[:priority]).to eq("critical")
      expect(Familiar::Context.send(:slim_chore, ordinary)).not_to have_key(:priority)
    end

    it "surfaces a bump on the context row as the level the chore ranks at" do
      bumped = create(:chore, created_by_user: user, priority: :normal)
      bumped.bump_priority!(:high)

      expect(Familiar::Context.send(:slim_chore, bumped)[:priority]).to eq("high")
    end
  end

  # On-demand historical daily-chore progress (a TALENT, not preloaded context).
  describe "history" do
    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
      allow(::Arcana).to receive(:invoke)
    end

    def daily(name)
      chore = household.chores.create!(created_by_user: user, name: name)
      ChoreDaily.create!(user: user, chore: chore, sort_order: 0)
      chore
    end

    def complete(chore, day)
      ChoreCompletion.create!(user: user, chore: chore, completed_at: day.to_time.change(hour: 9), day_key: day)
    end

    describe Familiar::ChoreHistory do
      it "reports per-day done/total/missed against the daily list" do
        water = daily("Water")
        teeth = daily("Teeth")
        today = user.perceived_today

        complete(water, today)
        complete(teeth, today)      # today: both done
        complete(water, today - 1)  # yesterday: only Water

        rows = described_class.progress(user, days: 2)
        yesterday = rows.find { |r| r[:date] == today - 1 }
        now       = rows.find { |r| r[:date] == today }

        expect(yesterday).to include(done: 1, total: 2, missed: ["Teeth"])
        expect(now).to include(done: 2, total: 2, missed: [])
      end

      it "returns empty when there are no daily chores" do
        expect(described_class.progress(user, days: 7)).to eq([])
      end
    end

    describe "chore_history talent" do
      let(:partner) { create(:user) }
      let(:chore) { household.chores.create!(created_by_user: user, name: "Feed Whisper") }

      before { ChoreHouseholdMembership.create!(chore_household: household, user: partner) }

      def history(payload) = run(:chore_history, payload).first

      it "credits each completion across the household and counts them per person", :aggregate_failures do
        today = user.perceived_today
        complete(chore, today)
        ChoreCompletion.create!(user: partner, chore: chore, completed_at: 1.day.ago, day_key: today - 1)
        ChoreCompletion.create!(user: partner, chore: chore, completed_at: 2.days.ago, day_key: today - 2)
        ChoreCompletion.create!(user: partner, chore: chore, completed_at: 20.days.ago, day_key: today - 20)

        result = history({ chore: "whisper", days: 5 })

        expect(result[:total]).to eq(3)
        expect(result[:counts]).to eq(user.first_name => 1, partner.first_name => 2)
        expect(result[:done].length).to eq(3)
      end

      it "leaves out a skipped occurrence" do
        ChoreCompletion.create!(
          user: user, chore: chore, completed_at: 1.hour.ago, day_key: user.perceived_today, occurrence_skipped: true,
        )

        expect(history({ chore: "whisper" })[:total]).to eq(0)
      end
    end

    describe "chore_progress talent" do
      it "hands the per-day summary back in the same turn, with no chip" do
        water = daily("Water")
        complete(water, user.perceived_today)
        convo = user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)

        result = Familiar::Oracle::Turn.resolve_talent(
          Familiar::Talents[:chore_progress],
          { call_id: "call_1", name: :chore_progress, arguments: { days: 3 } },
          user: user, conversation: convo,
        )

        expect(result[:status]).to eq(:answered)
        expect(result[:progress].join("\n")).to include("all 1 done")
        expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
        expect(convo.messages.where("metadata->>'kind' = 'familiar_activity'").count).to eq(0)
      end
    end
  end

  # Changing a completion that has already landed.
  describe "edit_chore_completion" do
    let(:chore)  { create(:chore, created_by_user: user, name: "8oz Water") }
    let(:talent) { Familiar::Talents[:edit_chore_completion] }

    before {
      allow(ChoreBroadcaster).to receive(:broadcast_changes!)
      allow(ChoreStreak).to receive(:rebuild_for!)
    }

    def complete!(at:, note: nil)
      ChoreCompletion.create!(
        chore:        chore,
        user:         user,
        completed_at: at,
        day_key:      ChoreDay.current(user, at: at),
        note:         note,
      )
    end

    def edit(payload)
      confirm = talent[:confirm].call(payload, ctx)
      merged  = payload.merge(confirm[:resolved] || {})
      result  = Interaction.start(user, source: :familiar) { talent[:execute].call(merged, ctx) }
      { confirm: confirm, merged: merged, result: result, label: talent[:label].call(merged, ctx) }
    end

    it "puts a note on the completion that just landed" do
      completion = complete!(at: 5.minutes.ago)

      out = edit({ chore: "water", note: "Hint Raspberry" })

      expect(completion.reload.note).to eq("Hint Raspberry")
      expect(out[:result][:changed]).to eq(1)
    end

    # complete_chore(count: 2) writes two rows, so "both of them" has to reach
    # past the single newest one.
    it "reaches back over several recent completions" do
      older  = complete!(at: 10.minutes.ago)
      newer  = complete!(at: 5.minutes.ago)
      oldest = complete!(at: 3.hours.ago)

      out = edit({ chore: "water", note: "Hint Raspberry", recent: 2 })

      expect(newer.reload.note).to eq("Hint Raspberry")
      expect(older.reload.note).to eq("Hint Raspberry")
      expect(oldest.reload.note).to be_blank
      expect(out[:result][:changed]).to eq(2)
    end

    it "corrects the time and moves the chore-day with it" do
      completion = complete!(at: 5.minutes.ago)
      target     = Familiar::TimeParser.parse_past("2 hours ago", user: user)

      edit({ chore: "water", at: "2 hours ago" })

      expect(completion.reload.completed_at).to be_within(1.minute).of(target)
      expect(completion.day_key).to eq(ChoreDay.current(user, at: target))
      expect(ChoreStreak).to have_received(:rebuild_for!).with(user, chore)
    end

    it "refuses when there's no completion to edit" do
      expect { talent[:confirm].call({ chore: "water", note: "x" }, ctx) }.to raise_error(
        /no matching completion/,
      )
    end

    it "refuses a call that changes nothing, and edits fewer than requested when only one exists" do
      complete!(at: 5.minutes.ago)

      expect { talent[:confirm].call({ chore: "water" }, ctx) }.to raise_error(/note or a time/)
      expect(edit({ chore: "water", note: "Hint Raspberry", recent: 2 })[:result][:changed]).to eq(1)
    end

    describe "dispel" do
      it "restores every note it overwrote, not just the first" do
        first  = complete!(at: 10.minutes.ago, note: "plain")
        second = complete!(at: 5.minutes.ago, note: "also plain")

        edit({ chore: "water", note: "Hint Raspberry", recent: 2 })
        Dispel.call(user)

        expect(first.reload.note).to eq("plain")
        expect(second.reload.note).to eq("also plain")
      end

      it "is put back by a dispel of the call that made it" do
        completion = complete!(at: 5.minutes.ago, note: "plain")
        payload = { chore: "water", note: "Hint Raspberry" }
        Familiar::Talents.dispatch(talent, payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
        expect(completion.reload.note).to eq("Hint Raspberry")

        Dispel.call(user)

        expect(completion.reload.note).to eq("plain")
      end
    end
  end

  # Making a chore, and changing one, run the moment the familiar proposes them — a
  # pre-checked row that unticks back off rather than an empty box waiting on a
  # tap. The row is only honest if the dispel works.
  describe "writing without a tap" do
    let!(:convo) {
      user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
    }

    before {
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(::Arcana).to receive(:invoke).and_return(true)
    }

    def propose!(marker)
      msg = convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "ok", delivered_at: Time.current,
      )
      Familiar::ProposalBuilder.create(user: user, message: msg, markers: [marker])
    end

    def untick!(result)
      action = result[:action]
      Familiar::ProposalExecutor.dispel!(action.id, action.buttons.first["id"])
    end

    # Nothing has hung off it yet, so unticking takes it away entirely; one done
    # since stays (Dispel::Dependents).
    it "makes one without a tap, leaves a dispellable ticked row, and deletes it on untick" do
      result = nil
      expect {
        result = propose!({ talent_name: :create_chore, payload: { name: "Dust shelves" } })
      }.to change { household.chores.where(name: "Dust shelves").count }.by(1)

      row = result[:action].buttons.first
      expect(row["status"]).to eq("executed")
      expect(row["dispellable"]).to be(true)

      untick!(result)

      expect(Chore.unscoped.where(name: "Dust shelves")).to be_empty
    end

    describe "changing one" do
      let!(:chore) { create(:chore, name: "Vacuum", created_by_user: user) }

      it "lands the change on arrival and puts the old values back when unticked" do
        result = propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", name: "Hoover" } })
        expect(chore.reload.name).to eq("Hoover")

        untick!(result)

        expect(chore.reload.name).to eq("Vacuum")
      end

      # Archiving through the edit talent is still an edit, so unticking has to
      # un-archive rather than leaving it hidden.
      it "brings one back that the edit archived" do
        result = propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", disabled: "true" } })
        expect(chore.reload).to be_archived

        untick!(result)

        expect(chore.reload).not_to be_archived
      end
    end

    # Moving when a chore is next due, without touching how often it repeats.
    #
    # The date is the whole difficulty. A bare "2026-08-05" parsed in Time.zone
    # (UTC app-wide) is 6pm on the 4th locally, and the chore day runs 4am to 4am
    # — so both the zone and the rollover push a naive parse into the day before.
    # Every example fixes the clock where those disagree.
    describe "setting when one is next due" do
      let(:zone)   { ActiveSupport::TimeZone["America/Denver"] }
      let(:now)    { zone.local(2026, 8, 2, 9, 0) }
      let!(:chore) { create(:chore, name: "Vacuum", created_by_user: user) }

      def due_day_after(payload)
        Timecop.freeze(now) { propose!({ talent_name: :edit_chore, payload: payload }) }
        ChoreDay.current(user, at: chore.reload.marked_due_at)
      end

      it "lands on the day they named, not the evening before it, and leaves the recurrence alone" do
        before_rec = chore.recurrence

        expect(due_day_after({ chore: "Vacuum", due: "2026-08-05" })).to eq(Date.new(2026, 8, 5))
        expect(chore.reload.recurrence).to eq(before_rec)
      end

      it "keeps the hour when one is actually given" do
        Timecop.freeze(now) {
          propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", due: "2026-08-05T18:30:00-06:00" } })
        }

        expect(chore.reload.marked_due_at.in_time_zone(zone).hour).to eq(18)
      end

      it "clears one on request" do
        chore.update!(marked_due_at: now)

        Timecop.freeze(now) { propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", due: "none" } }) }

        expect(chore.reload.marked_due_at).to be_nil
      end

      it "puts the old due date back when unticked" do
        chore.update!(marked_due_at: zone.local(2026, 8, 10, 4, 0))
        result = Timecop.freeze(now) {
          propose!({ talent_name: :edit_chore, payload: { chore: "Vacuum", due: "2026-08-05" } })
        }

        untick!(result)

        expect(ChoreDay.current(user, at: chore.reload.marked_due_at)).to eq(Date.new(2026, 8, 10))
      end

      # Silently not moving it is the bad outcome: they'd be told it was done.
      it "refuses a date it can't read rather than quietly doing nothing" do
        unreadable = { chore: "Vacuum", due: "sometime-ish" }
        expect { Familiar::Talents[:edit_chore][:confirm].call(unreadable, ctx) }.to raise_error(/couldn't read/i)
      end
    end

    describe "a due date given at creation" do
      it "lands on the day they named" do
        zone = ActiveSupport::TimeZone["America/Denver"]

        Timecop.freeze(zone.local(2026, 8, 2, 9, 0)) {
          propose!({ talent_name: :create_chore, payload: { name: "Water plants", due: "2026-08-05" } })
        }

        chore = household.chores.find_by(name: "Water plants")
        expect(ChoreDay.current(user, at: chore.marked_due_at)).to eq(Date.new(2026, 8, 5))
      end
    end
  end

  # Marking a chore done on behalf of somebody else in the house. The credit has
  # to land on THEM - pebbles, streak, their card - while the row still records
  # who actually pressed it, because that is what keeps the recorder's own
  # automations firing (see ChoreCompletion#invocation_targets).
  describe "completing it for somebody else" do
    # The chore day turns over at 4am local, so a run before then reads
    # "yesterday" as two days back.
    around { |example| travel_to(Time.utc(2026, 9, 16, 18, 0)) { example.run } }

    let(:user)      { create(:user, username: "rowan") }
    let(:recorder)  { user }
    let(:housemate) { create(:user, username: "wren") }
    let!(:chore) { household.chores.create!(created_by_user: recorder, name: "Recycling", reward_pebbles: 2) }

    before do
      housemate.update!(chore_household_id: household.id)
      ChoreHouseholdMembership.create!(chore_household: household, user: housemate, role: :member)
      allow(::Arcana).to receive(:invoke)
      allow(ChoreBroadcaster).to receive(:broadcast_changes!)
    end

    def complete(payload, user: recorder)
      talent   = Familiar::Talents[:complete_chore]
      confirm  = talent[:confirm].call(payload, Familiar::TalentContext.new(user))
      resolved = payload.merge(confirm[:resolved])
      # Familiar::Oracle::Turn asks this between resolving and running, and it is the
      # only thing standing between a clarification and a duplicate row.
      talent[:guard]&.call(resolved, Familiar::TalentContext.new(user))
      result   = talent[:execute].call(resolved, Familiar::TalentContext.new(user))
      [result, resolved, confirm, talent]
    end

    it "credits and pays the housemate, records who marked it, and tells both people's devices", :aggregate_failures do
      result, resolved, _confirm, talent = nil
      expect {
        result, resolved, _confirm, talent = complete({ chore: "Recycling", credit_to: "wren" })
      }.to change { housemate.reload.chore_completions.sum(:paid_pebbles) }.by(2)
      completion = ChoreCompletion.find(result[:chore_completion_id])

      expect(resolved[:credit_user_id]).to eq(housemate.id)
      expect(completion.user).to eq(housemate)
      expect(completion.recorded_by_user).to eq(recorder)
      expect(completion.anonymous).to be(false)
      expect(recorder.reload.chore_completions.count).to eq(0)
      expect(talent[:label].call(resolved, Familiar::TalentContext.new(recorder))[:sub]).to include("wren")

      expect(ChoreBroadcaster).to have_received(:broadcast_changes!).with(housemate, anything, anything)
      expect(ChoreBroadcaster).to have_received(:broadcast_changes!).with(recorder, anything, anything)

      # The recorder can still reach it to edit or undo.
      expect(Familiar::TalentContext.new(recorder).resolve_chore_completion("Recycling")&.id).to eq(completion.id)
    end

    it "leaves an ordinary completion untouched" do
      result, resolved = complete({ chore: "Recycling" })
      completion = ChoreCompletion.find(result[:chore_completion_id])

      expect(resolved).not_to have_key(:credit_user_id)
      expect(completion.user).to eq(recorder)
      expect(completion.recorded_by_user).to be_nil
    end

    it "treats crediting yourself as an ordinary completion" do
      result, resolved = complete({ chore: "Recycling", credit_to: "rowan" })
      completion = ChoreCompletion.find(result[:chore_completion_id])

      expect(resolved).not_to have_key(:credit_user_id)
      expect(completion.recorded_by_user).to be_nil
    end

    it "refuses a name nobody in the house goes by" do
      expect { complete({ chore: "Recycling", credit_to: "Marguerite" }) }.to raise_error(
        /nobody in the house/,
      )
    end

    it "records against the credited person's own half of a split chore" do
      mine = household.chores.create!(
        created_by_user: recorder, name: "Teeth (mine)", parent_chore: chore, assigned_to_user: recorder,
      )
      theirs = household.chores.create!(
        created_by_user: recorder, name: "Teeth (theirs)", parent_chore: chore, assigned_to_user: housemate,
      )
      result, = complete({ chore: "Recycling", credit_to: "wren" })

      expect(ChoreCompletion.find(result[:chore_completion_id]).chore).to eq(theirs)
      expect(mine.chore_completions.count).to eq(0)
    end

    describe "undoing one" do
      before { allow(ChoreStreak).to receive(:rebuild_for!) }

      it "rebuilds the credited person's streak, not the actor's" do
        result, = complete({ chore: "Recycling", credit_to: "wren" })
        completion = ChoreCompletion.find(result[:chore_completion_id])

        ChoreCompletionUndoer.call(recorder, completion)

        expect(ChoreStreak).to have_received(:rebuild_for!).with(housemate, chore)
        expect(ChoreStreak).not_to have_received(:rebuild_for!).with(recorder, chore)
      end
    end

    # `merge_key` settles duplicates within one card and cannot see the card
    # above it, so the guard checks what is already recorded.
    describe "recording the same one twice" do
      it "refuses a second completion for the same person on the same day" do
        complete({ chore: "Recycling", credit_to: "wren" })

        expect { complete({ chore: "Recycling", credit_to: "wren" }) }.to raise_error(
          /already marked done .* \(#{recorder.first_name} marked it for them\)/,
        )
        expect(chore.chore_completions.count).to eq(1)
      end

      # Two people doing the same chore is two rows, and always was - the
      # duplicate is per PERSON.
      it "lets a housemate do the one the recorder already did" do
        complete({ chore: "Recycling" })

        expect { complete({ chore: "Recycling", credit_to: "wren" }) }.not_to raise_error
        expect(chore.chore_completions.count).to eq(2)
      end

      # The day the row would LAND on, not today. Yesterday is worked out in the
      # person's zone because `ChoreDay` is (4am America/Denver boundary).
      it "reads the backdated day rather than the clock" do
        yesterday = recorder.timezone { (Time.current - 1.day).change(hour: 14) }.iso8601

        complete({ chore: "Recycling", at: yesterday, credit_to: "wren" })

        again = { chore: "Recycling", at: yesterday, credit_to: "wren" }
        expect { complete(again) }.to raise_error(/already marked done/)
        expect { complete({ chore: "Recycling", credit_to: "wren" }) }.not_to raise_error
      end

      # A chore meant to be done several times a day says so, and for those a
      # second row IS the point.
      it "leaves a chore with a daily target alone" do
        water = household.chores.create!(created_by_user: recorder, name: "Water", target_count: 4)
        complete({ chore: "Water" })

        expect { complete({ chore: "Water" }) }.not_to raise_error
        expect(water.chore_completions.count).to eq(2)
      end
    end
  end

  # An edit that changes nothing refuses rather than reporting success.
  describe "edit_chore with no field to change" do
    let!(:chore) {
      create(:chore, created_by_user: user, chore_household: household, name: "Charge Villager Car")
    }

    def confirm(payload) = Familiar::Talents[:edit_chore][:confirm].call(payload, ctx)

    it "refuses, naming the chore it meant, and leaves it untouched", :aggregate_failures do
      expect {
        expect { confirm(chore: "villager car") }.to raise_error(/Charge Villager Car/)
      }.not_to(change { chore.reload.updated_at })
    end

    # Everything the talent can actually change has to count as a reason to run.
    it "runs when any field it can change was given", :aggregate_failures do
      {
        name:     "Charge The Car",
        schedule: "every sunday",
        due:      "2026-09-01",
        assignee: user.first_name,
        priority: "high",
        disabled: "true",
      }.each do |field, value|
        expect { confirm(chore: "villager car", field => value) }.not_to raise_error, field.to_s
      end
    end

    # The guard is about an EMPTY edit, not an invalid one.
    it "still refuses a priority it doesn't recognize on its own terms" do
      expect { confirm(chore: "villager car", priority: "urgent") }.to raise_error(/unknown priority/)
    end
  end
end
