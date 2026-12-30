require "rails_helper"

RSpec.describe Familiar::Context do
  describe "what a turn is handed" do
    let!(:owner) { User.create!(username: "owner-#{SecureRandom.hex(4)}", password: "abcd1234!", password_confirmation: "abcd1234!") }
    let!(:household) {
      ChoreHousehold.create!(owner_user: owner, name: "Test HH").tap { |h|
        owner.update!(chore_household_id: h.id)
      }
    }
    let(:user) { owner.reload }
    let(:conversation) { user.conversations.create!(mode: :familiar) }
    let(:today) { user.perceived_today }

    # Two chores: one still-pending, one done today. Both dailies so
    # they land in chores_pending_today / chores_done_today.
    let!(:pending_chore) {
      Chore.create!(name: "Water plants", chore_household: household, created_by_user: owner, sharing_mode: :household, recurrence: { freq: "daily" })
    }
    let!(:done_chore) {
      Chore.create!(name: "Brush teeth", chore_household: household, created_by_user: owner, sharing_mode: :household, recurrence: { freq: "daily" })
    }
    before {
      ChoreDaily.create!(user: user, chore: pending_chore, sort_order: 0)
      ChoreDaily.create!(user: user, chore: done_chore,    sort_order: 1)
      ChoreCompletion.create!(
        user: user, chore: done_chore, completed_at: Time.current, day_key: today,
        paid_pebbles: 0, base_pebbles: 0, hot_multiplier: 1.0,
        achievement_bonus_pebbles: 0, payout_skipped: false,
      )
    }

    def chip(body, at:, talent: "cast_sigil", ok: true)
      conversation.messages.create!(
        user:       user,
        direction:  :inbound,
        state:      :delivered,
        body:       body,
        created_at: at,
        metadata:   { "kind" => "familiar_activity", "talent_name" => talent, "ok" => ok },
      )
    end

    # Every Familiar rescue funnels through Familiar::Errors.report, so a healthy
    # build that reports nothing is the canary for a silently-empty section.
    #
    # `recent_actions` is the only record of its own doing Familiar can consult
    # when told it didn't do something: what ran (chips, not prose), newest
    # first, inside the window, failures included.
    it "splits pending from done, carries identity and time, recent actions, and reports no errors", :aggregate_failures do
      allow(Familiar::Errors).to receive(:report).and_call_original
      chip("Called **HASS Blinds**", at: 20.minutes.ago)
      chip("Dark monitors", at: 2.minutes.ago, talent: "mac_command")
      chip("Called **HASS TV**", at: 1.minute.ago, ok: false)
      chip("Called **HASS Light**", at: 5.hours.ago)
      conversation.messages.create!(
        user: user, direction: :inbound, state: :delivered,
        body: "Kk! Monitors are out. *click*", metadata: { "kind" => "familiar" }
      )

      ctx = described_class.build(user, conversation)

      expect(ctx[:chores_pending_today].pluck(:name)).to include("Water plants")
      expect(ctx[:chores_pending_today].pluck(:name)).not_to include("Brush teeth")
      expect(ctx[:chores_done_today].pluck(:name)).to include("Brush teeth")
      expect(ctx[:chores_done_today].pluck(:name)).not_to include("Water plants")

      expect(ctx[:user_first_name]).to be_present
      expect(ctx[:timezone]).to eq("America/Denver")
      expect(ctx[:now_local]).to be_present

      actions = ctx[:recent_actions]
      expect(actions.pluck(:did)).to eq(["Called HASS TV", "Dark monitors", "Called HASS Blinds"])
      expect(actions.first[:ok]).to be(false)
      expect(actions.second[:talent]).to eq("mac_command")
      expect(actions.second[:at]).to be_present

      expect(Familiar::Errors).not_to have_received(:report)
    end
  end

  # A summons whose `options` is a bare hash must not raise inside the section,
  # which would empty the whole list.
  it "lists a summons with malformed options alongside the good ones, in the full build" do
    user  = User.create!(username: "summons-#{SecureRandom.hex(4)}", password: "abcd1234!", password_confirmation: "abcd1234!")
    convo = user.conversations.create!(name: "T", mode: :familiar, familiar_theme: "byte")
    Summons.create!(user: user, question: "Broken one", options: { "choices" => %w[a b] })
    Summons.create!(user: user, question: "Fine one", options: [{ "type" => "text", "question" => "How was it?" }])

    listed = described_class.send(:pending_summonses, user)

    expect(listed.detect { |p| p[:title] == "Fine one" }[:questions]).to eq(["How was it?"])
    expect(listed.detect { |p| p[:title] == "Broken one" }[:questions]).to eq([])
    expect(described_class.build(user, convo)[:pending_summonses].pluck(:title)).to include("Broken one", "Fine one")
  end

  it "says which sections make an item high or very high on a list a hearth shows" do
    user  = User.create!(username: "hearth-#{SecureRandom.hex(4)}", password: "abcd1234!", password_confirmation: "abcd1234!")
    list  = List.create!(name: "GO").tap { |l| UserList.create!(user: user, list: l, is_owner: true) }
    other = List.create!(name: "Groceries").tap { |l| UserList.create!(user: user, list: l, is_owner: true) }
    wired = { "list_id" => list.id, "very_high" => "Urgent", "high" => "Soon" }
    user.conversations.create!(
      mode:           :familiar,
      name:           "Garage",
      familiar_theme: "byte",
      metadata:       { "hearth" => true, "hearth_list" => wired },
    )

    rows = described_class.send(:list_items, user).index_by { |row| row[:id] }

    expect(rows[list.id][:on_hearth]).to eq([{ pet: "Byte", very_high: "Urgent", high: "Soon" }])
    expect(rows[other.id]).not_to have_key(:on_hearth)
  end

  it "lists every active chore in chores_all, excluding archived, and nothing without a household" do
    user = create(:user)
    create(:chore, name: "Recycling Out", created_by_user: user)
    user.reload
    create(:chore, name: "Water Plants", created_by_user: user, chore_household: user.chore_household)
    archived = create(:chore, name: "Old Thing", created_by_user: user, chore_household: user.chore_household)
    archived.update!(archived_at: Time.current)

    roster = described_class.build(user, user.conversations.create!(mode: :familiar))[:chores_all]

    expect(roster).to include("Recycling Out", "Water Plants")
    expect(roster).not_to include("Old Thing")

    loner = create(:user)
    loner.update_column(:chore_household_id, nil)
    expect(described_class.build(loner, loner.conversations.create!(mode: :familiar))[:chores_all]).to eq([])
  end

  # Personal chores credit only the person who did them; household chores count
  # if ANYONE did them.
  describe "chore attribution" do
    let(:household) { create(:chore_household) }
    let(:rocco)     { create(:user) }
    let(:chelsea)   { create(:user) }
    let(:conversation) { rocco.conversations.create!(mode: :familiar) }

    before do
      ChoreHouseholdMembership.create!(chore_household: household, user: rocco,   role: :manager)
      ChoreHouseholdMembership.create!(chore_household: household, user: chelsea, role: :manager)
      rocco.update_column(:chore_household_id, household.id)
      chelsea.update_column(:chore_household_id, household.id)
    end

    def chore!(name, mode)
      create(:chore, name: name, chore_household: household, created_by_user: rocco, sharing_mode: mode)
        .tap { |chore| ChoreDaily.create!(user: rocco, chore: chore) }
    end

    def done!(chore, by)
      create(:chore_completion, chore: chore, user: by, day_key: rocco.perceived_today)
    end

    # A shared chore done by somebody else names who did it, so the bucket
    # doesn't read as a list of Rocco's wins.
    it "credits a personal chore only to its doer, a household one to anyone, naming the housemate", :aggregate_failures do
      teeth = chore!("Brush Teeth", :personal)
      feed  = chore!("Feed Whisper", :household)
      chore!("Pending Shared", :household)
      done!(teeth, chelsea)
      done!(feed, chelsea)

      ctx  = described_class.build(rocco, conversation)
      done = ctx[:chores_done_today].index_by { |c| c[:name] }

      expect(ctx[:chores_pending_today].pluck(:name)).to include("Brush Teeth")
      expect(done).not_to have_key("Brush Teeth")
      expect(done["Feed Whisper"][:by]).to eq(chelsea.first_name)
      expect(ctx[:chores_pending_today].find { |c| c[:name] == "Pending Shared" }).not_to have_key(:by)
    end

    # Hers to do, so it's on her Today and nobody else's - while still being a
    # chore Rocco can be credited with by name.
    it "leaves a household chore assigned to her out of his day", :aggregate_failures do
      chore!("Feed Spiders", :household).update!(assigned_to_user_id: chelsea.id)
      chore!("Bring Cans In", :household)

      ctx = described_class.build(rocco, conversation)

      expect(ctx[:chores_pending_today].pluck(:name)).to eq(["Bring Cans In"])
      expect(ctx[:chores_all]).to include("Feed Spiders")
    end

    # Both of them tapping it is a real thing that happens, and he did do it.
    it "credits a chore to Rocco without a :by when he did it, alone or alongside her" do
      teeth = chore!("Brush Teeth", :personal)
      feed  = chore!("Feed Whisper", :household)
      done!(teeth, rocco)
      done!(feed, chelsea)
      done!(feed, rocco)

      done = described_class.build(rocco, conversation)[:chores_done_today].index_by { |c| c[:name] }

      expect(done).to have_key("Brush Teeth")
      expect(done["Brush Teeth"]).not_to have_key(:by)
      expect(done["Feed Whisper"]).not_to have_key(:by)
    end
  end

  # A daily is something known cold; the thing stamped due today is the one
  # nobody remembers, so it leads.
  describe "pending chore order" do
    # Mid-day: between midnight and 4am the chore day hasn't rolled with the
    # calendar date (ChoreDay::CUTOFF_HOURS).
    around { |ex| travel_to(Time.zone.parse("2026-08-08 15:00 UTC")) { ex.run } }

    let(:user) { create(:user) }
    let(:today) { ChoreDay.current(user) }

    def daily(name)
      chore = create(:chore, name: name, created_by_user: user)
      user.chore_dailies.create!(chore: chore)
      chore
    end

    def due_today(name)
      create(:chore, name: name, created_by_user: user, marked_due_at: Time.current)
    end

    def hot(chore, multiplier)
      ChoreHotPick.create!(chore: chore, day_key: today, multiplier: multiplier)
      chore
    end

    def buckets
      Familiar::Context.send(:build_chore_buckets, user, today)
    end

    def pending_names
      buckets[:pending_today].pluck(:name)
    end

    def due_today_names
      buckets[:due_today].pluck(:name)
    end

    # A daily also stamped for today is still a habit.
    it "puts a one-off stamped for today first, hot picks by heat, then the dailies" do
      daily("Teeth").update!(marked_due_at: Time.current)
      due_today("Gutters")
      hot(daily("Litter"), 2)
      hot(daily("Wipe"), 5)

      expect(pending_names).to eq(%w[Gutters Wipe Litter Teeth])
    end

    # `chores_due_today` is the short list the briefing names from: the same
    # records with the habits taken out. A pin is a scoring decision; it says
    # nothing about whether today is different. Deliberately uncapped.
    describe "the briefing's own list" do
      it "holds every stamped one-off, carrying its multiplier, and nothing habitual or merely pinned", :aggregate_failures do
        daily("Teeth")
        hot(daily("Wipe"), 5)
        hot(create(:chore, name: "Litter", created_by_user: user), 5)
        %w[Dishes Mail].each { |name| hot(create(:chore, name: name, created_by_user: user), 2) }
        hot(due_today("Gutters"), 2)
        5.times { |i| due_today("Job #{i}") }

        rows = buckets[:due_today]
        expect(rows.pluck(:name)).to contain_exactly("Gutters", *Array.new(5) { |i| "Job #{i}" })
        expect(rows.find { |r| r[:name] == "Gutters" }[:hot]).to eq("2x")
      end

      it "comes back empty on a day that's only habits, keeping them in pending" do
        daily("Teeth")
        daily("Water")

        expect(due_today_names).to be_empty
        expect(pending_names).to contain_exactly("Teeth", "Water")
      end

      it "leaves one out once it's done" do
        chore = due_today("Gutters")
        create(:chore_completion, chore: chore, user: user)

        expect(due_today_names).to be_empty
      end
    end
  end

  # A chore day rolls at 4am (ChoreDay), the perceived day at 3am
  # (User#perceived_today). The buckets are keyed the ChoreDay way throughout,
  # so passing the perceived date would land everything a day off.
  describe "Familiar chores across the 3am-to-4am seam" do
    around { |ex| travel_to(Time.find_zone("America/Denver").parse("2026-08-08 03:30")) { ex.run } }

    let(:user) { create(:user) }
    let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }

    before { user.update!(chore_household_id: household.id) }

    it "counts a chore stamped in that hour as due and a completion as done, in the real context too", :aggregate_failures do
      expect(user.perceived_today).to eq(Date.new(2026, 8, 8))
      expect(ChoreDay.current(user)).to eq(Date.new(2026, 8, 7))

      create(:chore, name: "Gutters", created_by_user: user, marked_due_at: Time.current)
      teeth = create(:chore, name: "Teeth", created_by_user: user)
      user.chore_dailies.create!(chore: teeth)
      create(:chore_completion, chore: teeth, user: user)

      buckets = Familiar::Context.send(:build_chore_buckets, user, ChoreDay.current(user))
      expect(buckets[:due_today].pluck(:name)).to eq(["Gutters"])
      expect(buckets[:overdue_backlog]).to be_empty
      expect(buckets[:pending_today].pluck(:name)).not_to include("Teeth")
      expect(buckets[:done_today].pluck(:name)).to eq(["Teeth"])

      context = Familiar::Context.full(user, user.conversations.create!(mode: :familiar, name: "Familiar"))
      expect(context[:chores_due_today].pluck(:name)).to eq(["Gutters"])
      expect(context[:chores_overdue_backlog]).to be_empty
    end
  end

  # A chore whose SCHEDULE lands on today is named in the briefing's list,
  # unless its rhythm is every day or it sits in their daily rotation.
  describe "a chore the schedule puts on today" do
    # A Wednesday, mid-morning, well clear of the 3am-to-4am seam.
    around { |ex| travel_to(Time.find_zone("America/Denver").parse("2026-09-02 10:00")) { ex.run } }

    let(:user) { create(:user) }
    let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }

    before { user.update!(chore_household_id: household.id) }

    def scheduled(name, recurrence)
      create(:chore, name: name, created_by_user: user, chore_household: household, recurrence: recurrence)
    end

    def weekly(name)
      scheduled(name, { freq: "weekly", by_day: ["wed"] })
    end

    def buckets
      Familiar::Context.send(:build_chore_buckets, user, ChoreDay.current(user))
    end

    def due_names
      buckets[:due_today].pluck(:name)
    end

    # Only an interval of one is genuinely every day; a gap makes today
    # different from yesterday.
    it "names weekly, every-other-day and slower rhythms, and leaves the everyday ones out" do
      weekly("Take out trash bags")
      scheduled("Laundry", { freq: "relative", unit: "day", interval: 2 })
      scheduled("Trim Kitty Nails", { freq: "relative", unit: "week", interval: 2 })
      scheduled("Kitty Litter", { freq: "daily" })
      scheduled("Wash Water Bowls", { freq: "weekdays" })
      scheduled("Spray spiders", { freq: "relative", unit: "day", interval: 1 })

      expect(due_names).to contain_exactly("Take out trash bags", "Laundry", "Trim Kitty Nails")
    end

    # ChoreDaily is the person's own answer to "what do I do every day", so
    # how the row recurs doesn't matter, and nor does a hot pick on it.
    it "leaves a chore in their daily rotation out however it recurs, even as the biggest hot pick" do
      chore = weekly("Wordle")
      user.chore_dailies.create!(chore: chore)
      ChoreHotPick.create!(chore: chore, day_key: ChoreDay.current(user), multiplier: 5.0)

      expect(due_names).to be_empty
    end

    # A plain 2x is not news on its own, and a Tuesday-only chore on a Tuesday
    # is; a chore that is both must not fall between them.
    it "names a pinned one whose day this is, and not a pinned one whose day it isn't" do
      today = ChoreDay.current(user)
      mail  = scheduled("Go get mail", { freq: "weekly", by_day: [today.strftime("%a").downcase] })
      bins  = scheduled("Bins tomorrow", { freq: "weekly", by_day: [(today + 1).strftime("%a").downcase] })
      [mail, bins].each { |chore| ChoreHotPick.create!(chore: chore, day_key: today, multiplier: 2.0) }

      expect(due_names).to include("Go get mail")
      expect(due_names).not_to include("Bins tomorrow")
    end

    # `matches_day?` answers `date >= due_on` for relative and after_chore
    # schedules, so anything left undone would match every morning; it belongs
    # in the backlog, and the due_today flag on every row has to be true of it.
    describe "a chore that has been due since some earlier day" do
      def relative_chore(name, interval, last_done:)
        chore = scheduled(name, { freq: "relative", unit: "day", interval: interval })
        create(:chore_completion, chore: chore, user: user, day_key: last_done)
        chore
      end

      it "names and stamps one that comes round exactly today" do
        relative_chore("Refill Softener Salt", 7, last_done: ChoreDay.current(user) - 7)

        expect(due_names).to include("Refill Softener Salt")
        expect(buckets[:due_today].first[:due_today]).to eq(true)
      end

      it "moves one that has been due for days to the backlog, unstamped", :aggregate_failures do
        relative_chore("Refill Softener Salt", 7, last_done: ChoreDay.current(user) - 19)
        b = buckets

        expect(b[:due_today]).to be_empty
        expect(b[:overdue_backlog].pluck(:name)).to include("Refill Softener Salt")
        expect(b[:scheduled_today].pluck(:name)).to be_empty
        expect(b[:all_names]).to include("Refill Softener Salt")
        expect(b.values_at(:scheduled_today, :overdue_backlog, :pending_today).flatten.map { |row| row[:due_today] })
          .to all(be_falsey)
      end

      it "names a follower whose anchor came due today, but not one whose anchor was done earlier" do
        anchor = weekly("Take out trash bags")
        create(:chore_completion, chore: anchor, user: user, day_key: ChoreDay.current(user))
        scheduled("Bring trash cans in", { freq: "after_chore", unit: "day", interval: 0, anchor_chore_id: anchor.id })
        expect(due_names).to include("Bring trash cans in")

        old_anchor = weekly("Gather recycling")
        create(:chore_completion, chore: old_anchor, user: user, day_key: ChoreDay.current(user) - 3)
        scheduled("Bring bins in", { freq: "after_chore", unit: "day", interval: 1, anchor_chore_id: old_anchor.id })
        expect(due_names).not_to include("Bring bins in")
      end

      # A stamp is a person deciding, so the window it falls in is the whole test.
      it "leaves out one stamped due weeks ago" do
        create(:chore, name: "Trim Kitty Nails", created_by_user: user, chore_household: household,
          marked_due_at: 19.days.ago)

        expect(due_names).to be_empty
      end
    end

    # The shared noun IS the job ("it's trash day"); the ids are kept because
    # they are what `complete_chore` matches on. A verb is not a job.
    it "groups the bin run into trash and recycling, keeping every chore and id" do
      ["Gather trash", "Take out trash bags", "Take trash cans out", "Gather recycling", "Take out recycling"]
        .each { |name| weekly(name) }

      rows   = buckets[:due_today]
      groups = rows.group_by { |row| row[:group] }.transform_values { |rs| rs.pluck(:name).sort }

      expect(groups).to eq(
        "trash"     => ["Gather trash", "Take out trash bags", "Take trash cans out"],
        "recycling" => ["Gather recycling", "Take out recycling"],
      )
      expect(rows.pluck(:id).compact.uniq.length).to eq(5)
    end

    it "doesn't group on what you do, only on what it's about" do
      weekly("Take out trash bags")
      weekly("Take the dog out")

      expect(buckets[:due_today].filter_map { |row| row[:group] }).to be_empty
    end
  end

  # A one-off that fired stays visible for two days, marked finished: an
  # absence leaves the transcript as the only source, and a transcript says a
  # reminder exists without saying which day.
  describe "upcoming_reminders" do
    let(:user)   { create(:user) }
    let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

    before { allow(MonitorChannel).to receive(:broadcast_to) }

    def reminder!(body:, fire_at:, **attrs)
      FamiliarReminder.create!(user: user, conversation: convo, body: body, fire_at: fire_at, **attrs)
    end

    # A recurring reminder never sets `fired_at` — it rolls `fire_at` forward
    # and reports `last_fired` — so it must not also show as finished.
    it "marks a recent one-off as already rang, drops a stale one, and leaves pending, recurring and cancelled rows as they are", :aggregate_failures do
      reminder!(body: "Check the swim schedule", fire_at: 14.hours.ago, fired_at: 14.hours.ago)
      reminder!(body: "Old news", fire_at: 8.days.ago, fired_at: 8.days.ago)
      reminder!(body: "Vet appt", fire_at: 2.hours.from_now)
      reminder!(
        body: "Water the flower bed", fire_at: 22.hours.from_now, last_fired_at: 2.hours.ago,
        recurrence: { "kind" => "daily", "at" => "08:00" }
      )
      reminder!(body: "Nevermind this", fire_at: 3.hours.ago, cancelled_at: 4.hours.ago)

      rows  = described_class.build(user, convo)[:upcoming_reminders]
      named = rows.group_by { |r| r[:body] }

      swim = named["Check the swim schedule"].first
      expect(swim[:status]).to eq(:already_rang)
      expect(swim[:rang]).to be_present
      expect(swim).not_to have_key(:fire_at)

      expect(named).not_to have_key("Old news")

      vet = named["Vet appt"].first
      expect(vet[:fire_at]).to be_present
      expect(vet[:status]).to be_nil

      expect(named["Water the flower bed"].length).to eq(1)
      expect(named["Water the flower bed"].first[:last_fired]).to be_present

      expect(named["Nevermind this"].first[:status]).to eq(:off)
    end

    # The same words an agenda item uses, from the same mapping; the briefing
    # drops the everyday ones on this tag.
    it "tags how often each repeats, legacy shape included, and a one-off not at all", :aggregate_failures do
      reminder!(body: "Do Dishes.", fire_at: 4.hours.from_now, recurrence: { "freq" => "daily", "at" => "15:00" })
      reminder!(body: "Grab my Loops", fire_at: 4.hours.from_now, recurrence: { "kind" => "daily", "at" => "07:54" })
      reminder!(body: "Water the ferns", fire_at: 4.hours.from_now,
        recurrence: { "freq" => "weekly", "at" => "18:00", "by_day" => ["sunday"] })
      reminder!(body: "Call the vet back", fire_at: 4.hours.from_now)

      rows = described_class.build(user, convo)[:upcoming_reminders].index_by { |r| r[:body] }

      expect(rows["Do Dishes."][:cadence]).to eq("daily")
      expect(rows["Grab my Loops"][:cadence]).to eq("daily")
      expect(rows["Water the ferns"][:cadence]).to eq("weekly (Sun)")
      expect(rows["Call the vet back"]).not_to have_key(:cadence)
    end
  end

  # The full attunement says what the spell filters on; a derived `scope` beside
  # it would only repeat a prefix of it.
  it "ships each attuned spell's full attunement and nothing derived from it" do
    user = create(:user)
    Spell.create!(user: user, name: "Transactions", attunement: "event:add name::Transaction", code: "", familiar_enabled: true)
    Spell.create!(user: user, name: "Good Morning", attunement: "goodMorning", code: "", familiar_enabled: true)

    entries = described_class.send(:attuned_spells, user.reload).index_by { |t| t[:name] }

    expect(entries["Transactions"][:attunement]).to eq("event:add name::Transaction")
    expect(entries["Transactions"]).not_to have_key(:scope)
    expect(entries["Good Morning"].values).to contain_exactly(entries["Good Morning"][:id], "Good Morning", "goodMorning")
  end

  # ONE absolute template for the section rather than a url per row, filled
  # by id: a slug is derived from a name that gets renamed, and a pure-emoji
  # name parameterizes to nothing.
  describe "lists" do
    it "lists each list with its section names, ordered, dropping empties" do
      user = create(:user)
      groceries = create(:list, user: user, name: "Groceries")
      create(:section, list: groceries, name: "Produce", sort_order: 2)
      create(:section, list: groceries, name: "Dairy",   sort_order: 1)
      create(:list, user: user, name: "Todos") # no sections

      lists = described_class.send(:lists, user)[:items]
      groceries_entry = lists.find { |l| l[:name] == "Groceries" }
      todos_entry     = lists.find { |l| l[:name] == "Todos" }

      expect(groceries_entry[:sections]).to eq(%w[Produce Dairy]) # sort_order DESC
      expect(todos_entry).not_to have_key(:sections)
    end
  end


  describe "a list's own link" do
    let(:user) { create(:user) }

    def section
      described_class.send(:lists, user.reload)
    end

    def entry(name)
      section[:items].detect { |l| l[:name] == name }
    end

    def list!(name)
      List.create!(name: name).tap { |list| user.user_lists.create!(list: list, is_owner: true) }
    end

    it "is one absolute url template, filled by a rename-proof id, with sections and no per-row url", :aggregate_failures do
      water   = list!("💧")
      grocery = list!("Grocery")
      grocery.sections.create!(name: "Produce", color: "#ffffff")

      expect(section[:url]).to eq("#{Familiar::AppPages.host}/lists/{id}")
      expect(section[:url]).to start_with("http")
      expect(water.parameterized_name).to be_blank
      expect(entry("💧")[:id]).to eq(water.id)
      expect(entry("Grocery")[:sections]).to eq(["Produce"])
      expect(entry("Grocery")).not_to have_key(:url)

      water.update!(name: "Water log")
      expect(entry("Water log")[:id]).to eq(water.id)
    end
  end

  # `label` is the bare chore name; what tells one row from another is on
  # `sublabel`, and a level-2 row's status says it already HAPPENED.
  describe "what a live proposal row says about itself" do
    let(:user) { create(:user) }
    let(:conversation) { user.conversations.create!(mode: :familiar) }

    def button(**overrides)
      {
        "id"          => 1,
        "label"       => "Take trash cans out",
        "sublabel"    => "credited to Wren\nat yesterday 2 pm",
        "talent_name" => "complete_chore",
        "status"      => "executed",
      }.merge(overrides)
    end

    def rows(*buttons)
      ConversationAction.create!(
        user:         user,
        conversation: conversation,
        kind:         :custom,
        talent_name:  "familiar_proposals",
        multi_select: true,
        buttons:      buttons,
        expires_at:   1.day.from_now,
      )
      described_class.send(:active_proposals, conversation.reload)
    end

    it "carries the detail and whether the row ran or was unticked" do
      row = rows(button, button("id" => 2, "status" => "dispelled")).first

      expect(row[:detail]).to eq("credited to Wren\nat yesterday 2 pm")
      expect(row[:status]).to eq("executed")
      expect(rows(button("status" => "dispelled")).last[:status]).to eq("dispelled")
    end

    it "leaves the keys off entirely when a row has neither" do
      row = rows(button("sublabel" => nil, "status" => nil)).first

      expect(row).not_to have_key(:detail)
      expect(row).not_to have_key(:status)
      expect(row[:summary]).to eq("Take trash cans out")
    end
  end

  describe "the agenda it reads" do
    let(:user)   { create(:user) }
    let(:conversation) { user.conversations.create!(mode: :familiar) }
    let(:agenda) { create(:agenda, user: user) }
    let(:schedule) { create(:agenda_schedule, agenda: agenda) }

    # "Today" is a real window in the user's zone, so an item placed a few hours
    # out lands in TOMORROW when the suite runs late in the evening. Mid-morning
    # keeps every relative offset below on the day the examples mean.
    around { |ex| travel_to(Time.zone.parse("2026-07-15 15:00 UTC")) { ex.run } }

    def item(attrs)
      create(:agenda_item, { agenda: agenda }.merge(attrs))
    end

    def built
      described_class.build(user, conversation)
    end

    def shared_in(permission)
      create(:agenda, user: create(:user)).tap { |a| AgendaShare.create!(agenda: a, user: user, permission: permission) }
    end

    # `passed` reads the END of an event (a task has no span, so its start), and
    # an all-day item is never passed. The context carries the short form of a
    # place, not the mailing address.
    it "hands over today's items with cadence, drive time, short place and passed flag", :aggregate_failures do
      monthly  = create(:agenda_schedule, agenda: agenda, recurrence: { "freq" => "monthly" })
      midnight = Time.current.in_time_zone(user.timezone).beginning_of_day
      item(name: "Vet appt", start_at: Time.current + 3.hours)
      item(name: "Standup", start_at: Time.current + 2.hours, agenda_schedule: schedule)
      item(name: "1:1 with Eric", start_at: Time.current + 2.hours, agenda_schedule: monthly)
      item(name: "Offsite", start_at: Time.current + 3.hours, metadata: { "travel" => { "travel_minutes" => 25 } })
      item(name: "Lunch", start_at: Time.current + 2.hours, location: "The Rose Establishment")
      item(name: "Hair trim", start_at: 2.hours.from_now, location: "1234 E 9400 S, Sandy, UT 84070")
      item(name: "Heads-down", kind: :event, start_at: Time.current - 30.minutes, end_at: Time.current + 8.hours)
      item(name: "Early sync", kind: :event, start_at: Time.current - 2.hours, end_at: Time.current - 90.minutes)
      item(name: "Call the vet", start_at: Time.current - 10.minutes)
      item(name: "Marcos Jones's birthday", all_day: true, start_at: midnight, end_at: midnight + 1.day)

      today = built[:today_agenda].index_by { |i| i[:title] }

      expect(today["Vet appt"][:cadence]).to be_nil
      expect(today["Standup"][:cadence]).to eq("daily")
      expect(today["1:1 with Eric"][:cadence]).to eq("monthly")
      expect(today["Offsite"][:drive_min]).to eq(25)
      expect(today["Lunch"][:where]).to eq("The Rose Establishment")
      expect(today["Hair trim"][:where]).to eq("Sandy")

      expect(today["Heads-down"]).not_to have_key(:passed)
      expect(today["Early sync"][:passed]).to be(true)
      expect(today["Call the vet"][:passed]).to be(true)

      # Everything in today_agenda IS today, so an all-day item says so rather
      # than reading as a duration.
      expect(today["Marcos Jones's birthday"]).to include(time: "today", all_day: true)
      expect(today["Marcos Jones's birthday"]).not_to have_key(:passed)
    end

    # The other people on an invite, by name: never the person themselves, and
    # never a bare address.
    it "names who else is on an invite", :aggregate_failures do
      pat = { "email" => "pat@clio.com", "display_name" => "Patrick MacAllister" }
      item(
        name:     "Rocco Nicholls - Clio Screening Interview",
        start_at: 2.days.from_now,
        metadata: {
          "organizer" => pat,
          "attendees" => [
            pat,
            { "email" => "me@example.com", "display_name" => "Rocco Nicholls", "self" => true },
            { "email" => "recruiting@clio.com", "display_name" => "recruiting@clio.com" },
          ],
        },
      )
      item(name: "Dentist", start_at: 2.days.from_now)

      upcoming = built[:upcoming_agenda].index_by { |i| i[:title] }

      expect(upcoming["Rocco Nicholls - Clio Screening Interview"][:with]).to eq("Patrick MacAllister")
      expect(upcoming["Dentist"]).not_to have_key(:with)
    end

    it "carries their guest list on an event, with where each person stands" do
      party = item(name: "Game night", start_at: 2.days.from_now)
      party.set_guests!([user.contacts.create!(name: "Carlos")], status: :confirmed)
      item(name: "Dentist", start_at: 2.days.from_now)

      upcoming = built[:upcoming_agenda].index_by { |i| i[:title] }

      expect(upcoming["Game night"][:guests]).to eq("Carlos (confirmed)")
      expect(upcoming["Dentist"]).not_to have_key(:guests)
    end

    # An all-day event is stored at the LOCAL midnight of its date, so a today
    # window of `now .. now+24h` would pull tomorrow's into today. A cancelled
    # ritual is a heads-up; a cancelled one-off is noise.
    it "hands over the rest of the week by day, with place, all-day tomorrows and cancelled rituals", :aggregate_failures do
      tomorrow_midnight = Time.current.in_time_zone(user.timezone).beginning_of_day + 1.day
      item(name: "Dentist", start_at: Time.current + 3.days)
      item(name: "Today thing", start_at: Time.current)
      item(name: "Pickup B and Saya", start_at: Time.current + 5.days, location: "airport")
      item(name: "Plunge with Wil", start_at: 5.days.from_now, location: "Horsetail Falls, Alpine, UT")
      item(name: "Andrew's Bday", all_day: true, start_at: tomorrow_midnight, end_at: tomorrow_midnight + 1.day)
      item(name: "No standup", start_at: Time.current + 1.day, agenda_schedule: schedule, status: :cancelled)
      item(name: "Dropped", start_at: Time.current + 2.days, status: :cancelled)

      context  = built
      upcoming = context[:upcoming_agenda].index_by { |i| i[:title] }

      expect(upcoming["Dentist"][:day]).to be_present
      expect(upcoming["Dentist"]).not_to have_key(:where)
      expect(upcoming).not_to have_key("Today thing")
      expect(upcoming["Pickup B and Saya"][:where]).to eq("airport")
      expect(upcoming["Plunge with Wil"][:where]).to eq("Horsetail Falls")

      expect(context[:today_agenda].pluck(:title)).not_to include("Andrew's Bday")
      expect(upcoming["Andrew's Bday"]).to include(day: "tomorrow", time: "all day")

      expect(upcoming["No standup"][:cancelled]).to be(true)
      expect(upcoming).not_to have_key("Dropped")
    end

    # The briefing is handed only the items that make the day unlike any other;
    # a direct question about the calendar still gets the whole thing. A normal
    # thing missing beats a normal thing present.
    it "gives the briefing a notable-only view of today and the week, leaving the full lists in place", :aggregate_failures do
      weekdays = create(:agenda_schedule, agenda: agenda, recurrence: { "freq" => "weekdays" })
      monthly  = create(:agenda_schedule, agenda: agenda, recurrence: { "freq" => "monthly" })
      item(name: "Standup", start_at: Time.current + 1.hour, agenda_schedule: weekdays)
      item(name: "Launch Readiness", start_at: Time.current + 3.hours)
      item(name: "One on one", start_at: Time.current + 2.hours, agenda_schedule: monthly)
      item(name: "Planning", start_at: Time.current + 4.hours, agenda_schedule: weekdays, status: :cancelled)
      item(name: "Later standup", start_at: Time.current + 2.days, agenda_schedule: weekdays)
      item(name: "Dentist", start_at: Time.current + 2.days)

      context = built

      expect(context[:today_notable].pluck(:title)).to include("Launch Readiness", "One on one", "Planning")
      expect(context[:today_notable].pluck(:title)).not_to include("Standup")
      expect(context[:upcoming_notable].pluck(:title)).to include("Dentist")
      expect(context[:upcoming_notable].pluck(:title)).not_to include("Later standup")
      expect(context[:today_agenda].pluck(:title)).to include("Standup")
    end

    describe "an interview's two rows" do
      let(:at) { Time.current + 2.hours }
      let(:invites) { create(:agenda, user: user) }

      def note_row(company, start_at: at)
        row = item(name: "Interview: #{company}", start_at: start_at)
        job = JobApplication.create!(user: user, company: company, color: "#388bfd", status: :active)
        note = job.notes.create!(body: "Booked", occurred_at: Time.current)
        note.update_columns(agenda_item_id: row.id)
        row
      end

      def invite(name, start_at: at)
        create(:agenda_item, agenda: invites, name: name, start_at: start_at, external_uid: SecureRandom.hex(6))
      end

      it "names it once, by the job note's row, today and later in the week" do
        note_row("Neighbor")
        invite("Onsite Interview with Neighbor")
        note_row("Acme", start_at: at + 2.days)
        invite("Onsite Interview with Acme", start_at: at + 2.days)

        context = built
        expect(context[:today_agenda].pluck(:title)).to eq(["Interview: Neighbor"])
        expect(context[:upcoming_agenda].pluck(:title)).to eq(["Interview: Acme"])
      end

      it "keeps an invite at another minute, from another company, or an unsynced row sharing the minute" do
        note_row("Neighbor")
        invite("Onsite Interview with Neighbor", start_at: at + 30.minutes)
        invite("Call with iCapital")
        item(name: "Neighbor prep", start_at: at)

        expect(built[:today_agenda].pluck(:title)).to contain_exactly(
          "Interview: Neighbor", "Onsite Interview with Neighbor", "Call with iCapital", "Neighbor prep"
        )
      end
    end

    # A share at :owner means the calendar is theirs too (Agenda#owned_by?); only
    # :owner carries co-ownership, so :editor and :viewer stay at arm's length.
    it "tags a partner's viewer- or editor-shared item as not theirs, and an owned or co-owned one as theirs", :aggregate_failures do
      viewer = shared_in(:viewer)
      create(:agenda_item, agenda: viewer, name: "Partner Ortho", start_at: Time.current + 2.hours)
      create(:agenda_item, agenda: shared_in(:editor), name: "Their Thing", start_at: Time.current + 2.hours)
      create(:agenda_item, agenda: shared_in(:owner), name: "Dinner", start_at: Time.current + 2.hours)
      item(name: "My Standup", start_at: Time.current + 1.hour)

      today = built[:today_agenda].index_by { |i| i[:title] }

      expect(today["Partner Ortho"][:mine]).to be(false)
      expect(today["Partner Ortho"][:owner]).to eq(viewer.user.first_name)
      expect(today["Their Thing"][:mine]).to be(false)
      expect(today["Dinner"]).not_to have_key(:mine)
      expect(today["Dinner"]).not_to have_key(:owner)
      expect(today["My Standup"]).not_to have_key(:mine)
    end

    # A partner's item is awareness, so the clash with one of theirs is what's
    # worth carrying; it is computed here because this layer holds real times.
    describe "a partner's item that runs into one of theirs" do
      let(:hers) { shared_in(:viewer) }

      it "marks only the partner's item that overlaps one of theirs", :aggregate_failures do
        item(name: "My Standup", start_at: Time.current + 1.hour, end_at: Time.current + 2.hours)
        item(name: "My Other",   start_at: Time.current + 90.minutes, end_at: Time.current + 150.minutes)
        create(:agenda_item, agenda: hers, name: "Her Ortho",
          start_at: Time.current + 90.minutes, end_at: Time.current + 150.minutes)
        create(:agenda_item, agenda: hers, name: "Her Yoga",
          start_at: Time.current + 4.hours, end_at: Time.current + 5.hours)

        today = built[:today_agenda].index_by { |i| i[:title] }

        expect(today["Her Ortho"][:collides_with]).to eq("My Standup")
        expect(today["Her Yoga"]).not_to have_key(:collides_with)
        expect(today["My Standup"]).not_to have_key(:collides_with)
        expect(today["My Other"]).not_to have_key(:collides_with)
      end

      # An all-day item would otherwise run into everything.
      it "does not let an all-day item collide with the day" do
        item(name: "My Standup", start_at: Time.current.beginning_of_day, all_day: true)
        create(:agenda_item, agenda: hers, name: "Her Ortho",
          start_at: Time.current + 90.minutes, end_at: Time.current + 150.minutes)

        expect(built[:today_agenda].find { |i| i[:title] == "Her Ortho" }).not_to have_key(:collides_with)
      end
    end

    # Every screen in the app honours the agenda filters, so Familiar does too.
    it "leaves out hidden series, one-offs and calendars, and nothing else", :aggregate_failures do
      series = create(:agenda_schedule, agenda: user.agendas.first, name: "Marcos' Birthday")
      item(name: "Marcos' Birthday", start_at: Time.current + 2.hours, agenda_schedule: series)
      hidden = item(name: "Dentist", start_at: Time.current + 2.hours)
      item(name: "Tech Retro", start_at: Time.current + 3.hours)
      other = create(:agenda, user: user)
      create(:agenda_item, agenda: other, name: "Payday", all_day: true, start_at: (Date.current + 2).beginning_of_day)

      expect(built[:today_agenda].pluck(:title)).to include("Marcos' Birthday", "Dentist")

      AgendaPreference.for(user).update!(
        hidden_schedule_ids: [series.id], hidden_item_ids: [hidden.id], hidden_agenda_ids: [other.id],
      )
      context = built

      expect(context[:today_agenda].pluck(:title)).to include("Tech Retro")
      expect(context[:today_agenda].pluck(:title)).not_to include("Marcos' Birthday", "Dentist")
      expect(context[:upcoming_agenda].pluck(:title)).not_to include("Payday")
    end

    # The same person's birthday on two of their own calendars is one thing. A
    # timed thing on two calendars is two commitments until something says
    # otherwise, so an all-day is the only shape this folds.
    it "folds one all-day thing on two calendars into one, and nothing else", :aggregate_failures do
      other = create(:agenda, user: user)
      day   = Date.current + 2
      at    = day.beginning_of_day + 9.hours
      item(name: "Marcos' Birthday", start_at: day.beginning_of_day, all_day: true)
      create(:agenda_item, agenda: other, name: "Marcos Jones's Birthday", start_at: day.beginning_of_day, all_day: true)
      create(:agenda_item, agenda: other, name: "Trash Day", start_at: day.beginning_of_day, all_day: true)
      item(name: "Pat's Birthday", start_at: day.beginning_of_day, all_day: true)
      create(:agenda_item, agenda: other, name: "Pat's Birthday", start_at: (day + 1).beginning_of_day, all_day: true)
      item(name: "Standup", start_at: at, end_at: at + 30.minutes)
      create(:agenda_item, agenda: other, name: "Standup", start_at: at, end_at: at + 30.minutes)

      titles = built[:upcoming_agenda].pluck(:title)

      expect(titles.grep(/Marcos/)).to eq(["Marcos' Birthday"])
      expect(titles).to include("Trash Day")
      expect(titles.grep(/Pat's/).length).to eq(2)
      expect(titles.grep(/Standup/).length).to eq(2)
    end

    # A departure time on a viewer's copy of somebody else's calendar is an
    # instruction to go to their appointment, so it stops reaching the model;
    # their ARRIVAL HOME is a fact about this person's evening and stays. A joint
    # calendar is one they both leave for.
    it "keeps departures on their own and co-owned items, drops them off a viewer's and a no-drive item", :aggregate_failures do
      # The chain recomputes a located event on commit; what's pinned is the READ.
      allow(AgendaTravelChainSyncWorker).to receive(:perform_async)
      travel = { "travel" => { "travel_minutes" => 27, "leave_at" => (Time.current + 2.hours).to_i } }
      viewer = shared_in(:viewer)
      mine   = user.agendas.first || create(:agenda, user: user)

      create(:agenda_item, agenda: mine, name: "My Drive", start_at: Time.current + 3.hours, metadata: travel)
      create(:agenda_item, agenda: shared_in(:owner), name: "Dinner Out", start_at: Time.current + 3.hours, metadata: travel)
      create(:agenda_item, agenda: viewer, name: "Her Hearth Meeting", start_at: Time.current + 3.hours, metadata: travel)
      create(
        :agenda_item, agenda: mine, name: "Breakfast At Home", start_at: 3.hours.from_now,
        metadata: { "travel" => { "travel_minutes" => 0, "travel_from_kind" => "home", "leave_at" => 3.hours.from_now.to_i } }
      )
      create(
        :agenda_item, agenda: viewer, name: "Her Yoga", kind: :event, location: "Mountain Yoga Sandy",
        start_at: 3.hours.from_now, end_at: 4.hours.from_now,
        metadata: {
          "travel" => {
            "travel_minutes"      => 27,
            "leave_at"            => 2.hours.from_now.to_i,
            "post_travel_seconds" => 1860,
            "post_travel_minutes" => 31,
          },
        }
      )

      today = built[:today_agenda].index_by { |i| i[:title] }

      expect(today["My Drive"]).to include(:leave_by, :drive_min)
      expect(today["Dinner Out"]).to include(:leave_by, :drive_min)
      expect(today["Breakfast At Home"]).not_to include(:leave_by, :drive_min)
      expect(today["Her Hearth Meeting"]).not_to include(:leave_by, :drive_min)
      expect(today["Her Hearth Meeting"]).to include(mine: false, owner: viewer.user.first_name)
      expect(today["Her Yoga"]).not_to include(:leave_by)
      expect(today["Her Yoga"][:home_by]).to eq(Familiar::Clock.at(4.hours.from_now.advance(minutes: 31), zone: user.timezone))
      expect(today["Her Yoga"][:drive_home_min]).to eq(31)
    end
  end
end
