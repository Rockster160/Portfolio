require "rails_helper"

RSpec.describe Chore, type: :model do
  let(:user) { create(:user) }

  describe "visibility + relative scheduling" do
    let(:today) { ChoreDay.current(user) }

    # `matches_day?` answers "can this be done today". `strictly_matches_day?`
    # answers "is today the day it comes round", which is what a briefing asks.
    describe "strictly_matches_day?" do
      def relative(interval, last_done:)
        chore = create(:chore, created_by_user: user,
          recurrence: { freq: :relative, unit: :day, interval: interval })
        create(:chore_completion, chore: chore, user: user, day_key: last_done)
        chore
      end

      it "is true on the day it comes round" do
        chore = relative(7, last_done: today - 7)

        expect(chore.matches_day?(today, user)).to eq(true)
        expect(chore.strictly_matches_day?(today, user)).to eq(true)
      end

      # The whole difference, in one example.
      it "is false once it is merely overdue, where matches_day? stays true" do
        chore = relative(7, last_done: today - 19)

        expect(chore.matches_day?(today, user)).to eq(true)
        expect(chore.strictly_matches_day?(today, user)).to eq(false)
      end

      it "is false before it is due at all" do
        chore = relative(7, last_done: today - 2)

        expect(chore.strictly_matches_day?(today, user)).to eq(false)
      end

      it "leaves a fixed recurrence exactly as matches_day? had it" do
        chore = create(:chore, created_by_user: user, recurrence: { freq: :weekly, by_day: [Chore::WEEKDAY_KEYS[today.wday]] })

        expect(chore.strictly_matches_day?(today, user)).to eq(chore.matches_day?(today, user))
      end

      describe "an after_chore follower" do
        let(:anchor) { create(:chore, created_by_user: user, recurrence: { freq: :daily }) }

        def follower(interval)
          create(:chore, created_by_user: user,
            recurrence: { freq: :after_chore, unit: :day, interval: interval, anchor_chore_id: anchor.id })
        end

        it "is true the day the anchor puts it on" do
          create(:chore_completion, chore: anchor, user: user, day_key: today)

          expect(follower(0).strictly_matches_day?(today, user)).to eq(true)
        end

        it "is false when the anchor was done days ago and it never got picked up" do
          create(:chore_completion, chore: anchor, user: user, day_key: today - 3)
          chore = follower(0)

          expect(chore.matches_day?(today, user)).to eq(true)
          expect(chore.strictly_matches_day?(today, user)).to eq(false)
        end
      end
    end

    describe "matches_day? — fixed recurrences (user-independent)" do
      it "daily — always matches" do
        chore = create(:chore, created_by_user: user, recurrence: { freq: :daily })
        expect(chore.matches_day?(today)).to eq(true)
        expect(chore.matches_day?(today - 100)).to eq(true)
      end

      it "weekdays — matches Mon-Fri only" do
        chore = create(:chore, created_by_user: user, recurrence: { freq: :weekdays })
        monday = Date.new(2026, 5, 25) # confirmed Mon
        saturday = Date.new(2026, 5, 30)
        expect(chore.matches_day?(monday)).to eq(true)
        expect(chore.matches_day?(saturday)).to eq(false)
      end

      it "custom :day — anchored on starts_on (fixed pattern, completion-independent)" do
        chore = create(:chore, created_by_user: user,
          starts_on: today,
          recurrence: { freq: :custom, interval: 5, unit: :day })
        expect(chore.matches_day?(today)).to eq(true)
        expect(chore.matches_day?(today + 1)).to eq(false)
        expect(chore.matches_day?(today + 5)).to eq(true)
        # Completion on today+1 must NOT shift the next-match — fixed schedule.
        create(:chore_completion, chore: chore, user: user, completed_at: (today + 1).to_time, day_key: today + 1)
        expect(chore.matches_day?(today + 5)).to eq(true)
        expect(chore.matches_day?(today + 6)).to eq(false)
      end
    end

    describe "matches_day? — relative (anchored on last completion for user)" do
      let(:chore) {
        create(:chore, created_by_user: user,
          starts_on: today,
          recurrence: { freq: :relative, interval: 5, unit: :day })
      }

      it "first appearance falls on starts_on when never completed" do
        expect(chore.matches_day?(today, user)).to eq(true)
        expect(chore.matches_day?(today - 1, user)).to eq(false)
      end

      it "shifts to last_completion + interval when completed" do
        create(:chore_completion, chore: chore, user: user, completed_at: today.to_time, day_key: today)
        expect(chore.matches_day?(today + 4, user)).to eq(false)
        expect(chore.matches_day?(today + 5, user)).to eq(true)
        expect(chore.matches_day?(today + 6, user)).to eq(true) # carries forward
      end

      it "is per-user — sharer's completion doesn't shift my schedule" do
        other = create(:user)
        household = share_chore_household!(other, user)
        shared = create(:chore, created_by_user: other, chore_household: household,
          starts_on: today,
          recurrence: { freq: :relative, interval: 5, unit: :day })
        create(:chore_completion, chore: shared, user: other, completed_at: today.to_time, day_key: today)

        expect(shared.matches_day?(today, user)).to eq(true)   # user has not done it
        expect(shared.matches_day?(today + 5, user)).to eq(true) # still due for user
      end

      it "supports weeks and months as units" do
        weekly = create(:chore, created_by_user: user,
          starts_on: today,
          recurrence: { freq: :relative, interval: 2, unit: :week })
        monthly = create(:chore, created_by_user: user,
          starts_on: today,
          recurrence: { freq: :relative, interval: 3, unit: :month })

        create(:chore_completion, chore: weekly, user: user, day_key: today)
        create(:chore_completion, chore: monthly, user: user, day_key: today)

        expect(weekly.matches_day?(today + 14, user)).to eq(true)
        expect(weekly.matches_day?(today + 13, user)).to eq(false)
        expect(monthly.matches_day?(today >> 3, user)).to eq(true)
        expect(monthly.matches_day?(today >> 2, user)).to eq(false)
      end
    end

    describe "monthly recurrence with nth-weekday" do
      it "matches the second Tuesday of every month" do
        chore = create(:chore, created_by_user: user,
          starts_on: Date.new(2026, 5, 12), # second Tuesday of May 2026
          recurrence: { freq: :monthly, by_set_pos: 2, by_day: ["tue"] })
        expect(chore.matches_day?(Date.new(2026, 5, 12))).to eq(true) # 2nd Tue May
        expect(chore.matches_day?(Date.new(2026, 6, 9))).to eq(true)  # 2nd Tue June
        expect(chore.matches_day?(Date.new(2026, 6, 2))).to eq(false) # 1st Tue June
      end

      it "matches the last Friday of every month" do
        chore = create(:chore, created_by_user: user,
          starts_on: Date.new(2026, 5, 29),
          recurrence: { freq: :monthly, by_set_pos: -1, by_day: ["fri"] })
        expect(chore.matches_day?(Date.new(2026, 5, 29))).to eq(true)  # last Fri May
        expect(chore.matches_day?(Date.new(2026, 5, 22))).to eq(false) # not last
        expect(chore.matches_day?(Date.new(2026, 6, 26))).to eq(true)  # last Fri June
      end
    end

    describe "cooldown_elapsed?" do
      let(:chore) { create(:chore, created_by_user: user, threshold_seconds: 6 * 3600) }

      it "true when there's no completion" do
        expect(chore.cooldown_elapsed?(user)).to eq(true)
      end

      it "false within the window, true after" do
        now = Time.current
        create(:chore_completion, chore: chore, user: user, completed_at: now - 1.hour, day_key: today)
        expect(chore.cooldown_elapsed?(user, now: now)).to eq(false)
        expect(chore.cooldown_elapsed?(user, now: now + 7.hours)).to eq(true)
      end

      it "ignores skipped-payout completions" do
        now = Time.current
        create(:chore_completion, chore: chore, user: user, completed_at: now - 1.hour, payout_skipped: true, day_key: today)
        expect(chore.cooldown_elapsed?(user, now: now)).to eq(true)
      end

      it "anonymous completions hold the cooldown like a real completion" do
        now = Time.current
        create(:chore_completion, chore: chore, user: user, completed_at: now - 1.hour,
          payout_skipped: true, anonymous: true, day_key: today,
          skipped_reason: "Marked done by someone outside the household")
        expect(chore.cooldown_elapsed?(user, now: now)).to eq(false)
        expect(chore.cooldown_elapsed?(user, now: now + 7.hours)).to eq(true)
      end
    end
  end

  describe "marked_due" do
    let(:chore) { create(:chore, created_by_user: user) }

    describe "ChoreCompletion does NOT clear the stamp synchronously" do
      # The mark stays until ChoreDailyResetWorker runs at the next
      # chore-day rollover. Holding the clear keeps today_visible? /
      # scheduled_due_on stable across same-day completions — completing
      # a chore must not change its slot in the Today tab.
      before { chore.update!(marked_due_at: 2.hours.ago) }

      it "keeps marked_due_at intact after a credited, skipped or anonymous completion" do
        create(:chore_completion, chore: chore, user: user)
        create(:chore_completion, chore: chore, user: user, payout_skipped: true)
        create(:chore_completion, chore: chore, user: user, anonymous: true)
        expect(chore.reload.marked_due_at).to be_present
      end
    end

    it "hides a chore marked due in the future from Today, whatever its schedule", :aggregate_failures do
      [
        [{ one_off: true, marked_due_at: 3.days.from_now }, false],
        [{ one_off: true, marked_due_at: Time.current }, true],
        [{ one_off: false, recurrence: { freq: "daily" }, marked_due_at: 3.days.from_now }, false],
        [{ one_off: false, recurrence: { freq: "daily" }, marked_due_at: nil }, true],
      ].each do |attrs, visible|
        chore = create(:chore, created_by_user: user, **attrs)
        expect(ChoreSerializer.new(chore, viewer: user).as_json[:today_visible]).to eq(visible), attrs.inspect
      end
    end
  end

  describe "Arcana invocations" do
    # A completion makes its own :chore_completion invocation; the mark it leaves
    # is cleared at the next-day rollover without firing :unmarked_due.
    it "fires `chore` with the action each lifecycle write stands for" do
      fired = []
      allow(::Arcana).to receive(:invoke) { |_u, scope, payload, **|
        fired << [payload[:action], payload[:name]] if scope == :chore
      }

      chore = create(:chore, created_by_user: user, name: "V")
      chore.update!(name: "Vacuum")
      chore.update!(marked_due_at: Time.current)
      create(:chore_completion, chore: chore, user: user)
      chore.update!(marked_due_at: nil)
      chore.update!(archived_at: Time.current)
      chore.destroy!

      expect(fired.map(&:first)).to eq(%i[created updated marked_due unmarked_due archived destroyed])
      expect(fired.first.last).to eq("V")
    end
  end

  describe "priority" do

    it "orders by the raw column with critical first" do
      none     = create(:chore, created_by_user: user, priority: :none)
      critical = create(:chore, created_by_user: user, priority: :critical)
      normal   = create(:chore, created_by_user: user, priority: :normal)

      ordered = described_class.where(id: [none, critical, normal]).order(priority: :desc).to_a
      expect(ordered).to eq([critical, normal, none])
    end

    describe ".priority_key" do
      it "normalizes casing and whitespace" do
        expect(described_class.priority_key(" Critical ")).to eq("critical")
        expect(described_class.priority_key(:high)).to eq("high")
      end

      it "returns nil for anything that isn't a level, rather than defaulting" do
        expect(described_class.priority_key("urgent")).to be_nil
        expect(described_class.priority_key("")).to be_nil
        expect(described_class.priority_key(nil)).to be_nil
      end
    end

    it "rides along on the Arcana invocation payload and is serialized with its sortable rank" do
      chore = create(:chore, created_by_user: user, priority: :critical)
      json = ChoreSerializer.new(chore, viewer: user).as_json

      expect(chore.arcana_attrs(action: :updated)[:priority]).to eq("critical")
      expect(json[:priority]).to eq("critical")
      expect(json[:priority_rank]).to eq(4)
    end
  end

  describe "target_count" do

    it "accepts 1 through 99 only", :aggregate_failures do
      { 0 => false, -1 => false, 1 => true, 99 => true, 100 => false }.each do |count, valid|
        expect(build(:chore, created_by_user: user, target_count: count).valid?).to eq(valid), count.to_s
      end
    end

    it "includes target_count in arcana_attrs payload" do
      chore = create(:chore, created_by_user: user, target_count: 4)
      expect(chore.arcana_attrs(action: :created)[:target_count]).to eq(4)
    end
  end

  describe "household visibility + cooldown" do
    let(:alice) { create(:user) }
    let(:bob)   { create(:user) }
    let(:carl)  { create(:user) }
    let!(:household) { create(:chore_household, owner_user: alice) }

    before do
      create(:chore_household_membership, chore_household: household, user: bob, role: :manager)
      [alice, bob].each(&:reload)
    end

    it "fans out a ChoreBroadcaster call on create, archival and destroy" do
      expect(ChoreBroadcaster).to receive(:broadcast_changes!).with(alice, kind_of(Chore)).exactly(3).times
      chore = Chore.create!(name: "Surprise", created_by_user: alice, chore_household: household, reward_pebbles: 1)
      chore.update!(archived_at: Time.current)
      chore.destroy!
    end

    describe "accessible_chores filtering" do
      it "personal + household with no assignee are visible to everyone in the household" do
        personal = create(:chore, created_by_user: alice, chore_household: household, sharing_mode: :personal)
        household_chore = create(:chore, created_by_user: alice, chore_household: household, sharing_mode: :household)

        expect(alice.accessible_chores).to include(personal, household_chore)
        expect(bob.accessible_chores).to include(personal, household_chore)
        expect(carl.accessible_chores).to be_empty
      end

      it "personal + assigned hides the chore from non-assignees entirely" do
        to_alice = create(:chore, created_by_user: alice, chore_household: household, sharing_mode: :personal, assigned_to_user: alice)
        to_bob   = create(:chore, created_by_user: alice, chore_household: household, sharing_mode: :personal, assigned_to_user: bob)

        expect(alice.accessible_chores).to include(to_alice)
        expect(alice.accessible_chores).not_to include(to_bob)
        expect(bob.accessible_chores).to include(to_bob)
        expect(bob.accessible_chores).not_to include(to_alice)
      end

      it "household + assigned stays grid-visible to everyone in the household" do
        house_assigned = create(:chore,
          created_by_user: alice, chore_household: household,
          sharing_mode: :household, assigned_to_user: bob)

        expect(alice.accessible_chores).to include(house_assigned)
        expect(bob.accessible_chores).to include(house_assigned)
      end

      it "users without a household see nothing" do
        create(:chore, created_by_user: alice, chore_household: household)
        expect(carl.accessible_chores).to be_empty
        expect(carl.chore_household_user_ids).to eq([carl.id])
      end
    end

    describe "Today visibility (household + assigned)" do
      it "today_visible? is true only for the assignee" do
        chore = create(:chore,
          created_by_user: alice, chore_household: household,
          sharing_mode: :household,
          assigned_to_user: bob, show_on_today_view: :always)
        alice_view = ChoreSerializer.new(chore, viewer: alice).as_json
        bob_view   = ChoreSerializer.new(chore, viewer: bob).as_json
        expect(alice_view[:today_visible]).to be(false)
        expect(bob_view[:today_visible]).to be(true)
      end

      it "with no assignee, Today follows normal show_on_today_view rules for everyone" do
        chore = create(:chore,
          created_by_user: alice, chore_household: household,
          sharing_mode: :household, show_on_today_view: :always)
        expect(ChoreSerializer.new(chore, viewer: alice).as_json[:today_visible]).to be(true)
        expect(ChoreSerializer.new(chore, viewer: bob).as_json[:today_visible]).to be(true)
      end
    end

    describe "cooldown — household shares the timer across the group" do
      let(:chore) {
        create(:chore, created_by_user: alice, chore_household: household,
          sharing_mode: :household, reward_pebbles: 5, threshold_seconds: 6 * 3600)
      }

      it "skips bob's payout inside alice's window and pays the next tapper after it" do
        base = Time.current
        travel_to(base) { ChoreCompleter.new(chore, alice).call }
        travel_to(base + 1.hour) {
          result = ChoreCompleter.new(chore, bob).call
          expect(result).to be_skipped
          expect(result.completion.paid_pebbles).to eq(0)
        }
        expect(alice.reload.chore_balance).to eq(5)
        expect(bob.reload.chore_balance).to eq(0)

        travel_to(base + 7.hours) {
          result = ChoreCompleter.new(chore, bob).call
          expect(result).not_to be_skipped
          expect(result.completion.paid_pebbles).to eq(5)
        }
      end
    end

    describe "cooldown — personal is independent per user" do
      let(:chore) {
        create(:chore, created_by_user: alice, chore_household: household,
          sharing_mode: :personal, reward_pebbles: 5, threshold_seconds: 6 * 3600)
      }

      it "both users get paid even when they tap minutes apart" do
        base = Time.current
        travel_to(base) { ChoreCompleter.new(chore, alice).call }
        travel_to(base + 5.minutes) { ChoreCompleter.new(chore, bob).call }
        expect(alice.reload.chore_balance).to eq(5)
        expect(bob.reload.chore_balance).to eq(5)
      end
    end

    describe "ChoreHousehold roles" do
      let(:member) { create(:user) }
      before { create(:chore_household_membership, chore_household: household, user: member, role: :member) }

      it "lets the owner and managers manage chores, and not members" do
        expect(household.manager?(alice)).to be(true)
        expect(bob.reload.can_manage_chores?).to be(true)
        expect(member.reload.can_manage_chores?).to be(false)
      end
    end
  end

  describe "households and balances" do

    it "ChoreDay returns date in user tz using 4am cutoff" do
      travel_to Time.zone.local(2026, 5, 28, 3, 30, 0) do
        expect(ChoreDay.current).to eq(Date.new(2026, 5, 27))
      end
      travel_to Time.zone.local(2026, 5, 28, 5, 0, 0) do
        expect(ChoreDay.current).to eq(Date.new(2026, 5, 28))
      end
    end

    it "User#chore_balance sums completions minus withdrawals" do
      create(:chore_completion, user: user, paid_pebbles: 12)
      create(:chore_completion, user: user, paid_pebbles: 5)
      create(:chore_withdrawal, user: user, amount_pebbles: 7)
      expect(user.chore_balance).to eq(10)
    end

    it "Household membership is unique per user" do
      household_a = create(:chore_household, owner_user: user)
      other = create(:user)
      create(:chore_household_membership, chore_household: household_a, user: other, role: :member)

      household_b = create(:chore_household, owner_user: create(:user))
      dup = ChoreHouseholdMembership.new(chore_household: household_b, user: other, role: :member)
      expect(dup).not_to be_valid
    end

    it "Owner gets an implicit manager membership" do
      household = create(:chore_household, owner_user: user)
      membership = household.memberships.find_by(user_id: user.id)
      expect(membership).to be_present
      expect(membership.role.to_sym).to eq(:manager)
    end
  end

  describe "#link_url" do

    def link_for(notes)
      build(:chore, created_by_user: user, notes: notes).link_url
    end

    it "is the first web address in the notes, without the sentence around it" do
      expect(link_for("From Cordelia · https://ardesian.com/emails/42.")).to eq("https://ardesian.com/emails/42")
      expect(link_for("(see https://example.com/a?b=1) then https://other.com")).to eq("https://example.com/a?b=1")
    end

    it "is nil when the notes carry no address" do
      expect(link_for("call the plumber")).to be_nil
      expect(link_for(nil)).to be_nil
    end
  end

  describe "priority bumps and escalation" do
    let(:chore) { create(:chore, created_by_user: user, name: "Trim Fae Nails", priority: :normal) }

    it "ranks at the bump until it's next done, and again if that's taken back", :aggregate_failures do
      chore.bump_priority!(:high)
      expect(chore.effective_priority).to eq("high")
      expect(chore.priority).to eq("normal")

      completion = ChoreCompleter.new(chore, user).call.completion
      expect(chore.reload.effective_priority).to eq("normal")

      completion.destroy!
      expect(chore.reload.effective_priority).to eq("high")
    end

    it "never ranks a chore below its own priority" do
      chore.update!(priority: :critical)
      chore.bump_priority!(:high)

      expect(chore.effective_priority).to eq("critical")
    end

    it "takes a bump off with none, and refuses a level that isn't one", :aggregate_failures do
      chore.bump_priority!(:high)
      chore.bump_priority!("none")

      expect(chore.reload.priority_bump).to be_nil
      expect(chore.effective_priority).to eq("normal")
      expect { chore.bump_priority!("asap") }.to raise_error(ArgumentError)
    end

    describe "escalating after a wait" do
      let(:tuesday) { Date.new(2026, 12, 15) }

      before {
        chore.update!(
          recurrence:          { freq: "weekly", by_day: ["tue"] },
          escalate_after_days: 7,
          escalate_to:         :high,
        )
        create(
          :chore_completion,
          chore:        chore,
          user:         user,
          day_key:      tuesday - 14,
          completed_at: ChoreDay.starts_at(tuesday - 14, user) + 8.hours,
        )
      }

      def row_on(day)
        travel_to(ChoreDay.starts_at(day, user) + 6.hours) {
          ChoreSerializer.new(chore.reload, viewer: user, day: day).as_json
        }
      end

      # Missed on the 8th, so on the 15th it has waited seven days, counted
      # from the first day it was missed rather than the latest.
      it "rises once it has waited the set days, keeping its own priority for the form", :aggregate_failures do
        expect(row_on(tuesday - 1)).to include(priority: "normal", priority_rank: 2)

        row = row_on(tuesday)
        expect(row).to include(priority: "high", priority_rank: 3, base_priority: "normal")
      end

      it "drops back the moment it's done" do
        travel_to(ChoreDay.starts_at(tuesday, user) + 6.hours) { ChoreCompleter.new(chore, user).call }

        expect(row_on(tuesday)[:priority]).to eq("normal")
      end
    end
  end

  describe "letting a scheduled day go when it was just done" do
    let(:tuesday) { Date.new(2026, 12, 15) }
    let(:chore) {
      create(
        :chore,
        created_by_user: user,
        name:            "Go get mail",
        recurrence:      { freq: "weekly", by_day: ["tue"] },
      )
    }

    around { |example| travel_to(Time.zone.local(2026, 12, 15, 12)) { example.run } }

    def done_on(date)
      create(
        :chore_completion,
        chore:        chore,
        user:         user,
        day_key:      date,
        completed_at: ChoreDay.starts_at(date, user) + 8.hours,
      )
    end

    def row_on(day)
      ChoreSerializer.new(chore.reload, viewer: user, day: day).as_json
    end

    it "comes due on its day anyway without the rule", :aggregate_failures do
      done_on(tuesday - 1)

      expect(chore.matches_day?(tuesday, user)).to be(true)
      expect(row_on(tuesday)[:due_today]).to be(true)
    end

    it "lets the day go when it was done within the window before it", :aggregate_failures do
      chore.update!(skip_if_done_within_days: 1)
      done_on(tuesday - 1)

      expect(chore.matches_day?(tuesday, user)).to be(false)
      expect(row_on(tuesday)).to include(due_today: false, today_visible: false)
      expect(row_on(tuesday + 1)[:today_visible]).to be(false)
      expect(chore.matches_day?(tuesday + 7, user)).to be(true)
    end

    it "keeps a day it was done before the window opened" do
      chore.update!(skip_if_done_within_days: 1)
      done_on(tuesday - 2)

      expect(chore.matches_day?(tuesday, user)).to be(true)
    end

    it "counts a completion on the day itself as that day's own" do
      chore.update!(skip_if_done_within_days: 1)
      done_on(tuesday)

      expect(chore.matches_day?(tuesday, user)).to be(true)
    end

    it "lets the day go on the upcoming calendar too" do
      chore.update!(skip_if_done_within_days: 2)
      done_on(tuesday + 5)

      expect(chore.upcoming_days(from: tuesday, days: 14, user: user)).to eq([tuesday, tuesday + 14])
    end
  end

  # `dismissed_until` is read against the CHORE-DAY, not the clock, and that is
  # the whole reason there is no cleanup job: a wave-off expires because the day
  # moved on, so nothing has to go round clearing it. Which means the 4am cutoff
  # is load-bearing here, and this is where it gets pinned down.
  describe "dismissal" do
    let(:chore) { build(:chore, created_by_user: user, name: "Vacuum") }

    describe "#dismissed?" do
      # Inclusive on purpose: a chore waved off "for today" carries today, and
      # today is the day it isn't being asked about.
      it "holds through the day it was made on and no further", :aggregate_failures do
        expect(chore.dismissed?(user)).to be(false)

        chore.dismissed_until = ChoreDay.current(user)
        expect(chore.dismissed?(user)).to be(true)

        chore.dismissed_until = ChoreDay.current(user) - 1
        expect(chore.dismissed?(user)).to be(false)
      end

      # 3am is still yesterday to a chore, so a wave-off made at 11pm has to
      # survive until the 4am cutoff rather than expiring at midnight. Getting
      # this wrong puts the chore back on the hearth in the middle of the night.
      it "survives midnight and ends at the 4am cutoff" do
        day = Date.new(2026, 10, 10)
        chore.dismissed_until = day
        zone = ActiveSupport::TimeZone["America/Denver"]

        expect(chore.dismissed?(user, at: zone.local(2026, 10, 10, 23, 30))).to be(true)
        expect(chore.dismissed?(user, at: zone.local(2026, 10, 11, 3, 30))).to be(true)
        expect(chore.dismissed?(user, at: zone.local(2026, 10, 11, 4, 30))).to be(false)
      end
    end

    describe ".dismissed_until_for" do
      let(:today) { ChoreDay.current(user) }

      # A month is a calendar month rather than 30 days, and a string span arrives
      # from params as readily as a symbol.
      it "lands each span on the chore-day it reaches", :aggregate_failures do
        expect(described_class.dismissed_until_for(:day, user)).to eq(today)
        expect(described_class.dismissed_until_for(:week, user)).to eq(today + 7)
        expect(described_class.dismissed_until_for(:month, user)).to eq(today + 1.month)
        expect(described_class.dismissed_until_for("week", user)).to eq(today + 7)
      end

      it "raises on a span it doesn't know rather than picking one" do
        expect { described_class.dismissed_until_for(:fortnight, user) }
          .to raise_error(ArgumentError, /fortnight/)
      end
    end

    describe ".tagged" do
      it "matches any of a chore's groups however it was typed, and nothing for an unused one", :aggregate_failures do
        home = create(:chore, created_by_user: user, name: "Vacuum", tags: ["Home"])
        multi = create(:chore, created_by_user: user, name: "Dishes", tags: ["Home", "Chores"])
        create(:chore, created_by_user: user, name: "Feed Whisper", tags: ["Pets"])

        expect(described_class.tagged("  HOME ")).to contain_exactly(home, multi)
        expect(described_class.tagged("chores")).to eq([multi])
        expect(described_class.tagged(["Errands", "Home"])).to contain_exactly(home, multi)
        expect(described_class.tagged("Workshop")).to eq([])
      end
    end

    describe "tag normalization on write" do
      it "trims, drops blanks, and de-dupes case-insensitively keeping the first" do
        chore = create(:chore, created_by_user: user, name: "Vacuum",
          tags: [" Home ", "home", "", "Chores"])

        expect(chore.reload.tags).to eq(["Home", "Chores"])
      end
    end

    describe ".tag_names" do
      it "lists each group once, ordered by how it reads" do
        create(:chore, created_by_user: user, name: "Vacuum", tags: ["home"])
        create(:chore, created_by_user: user, name: "Dishes", tags: ["home"])
        create(:chore, created_by_user: user, name: "Plants", tags: ["Pets"])
        create(:chore, created_by_user: user, name: "Nothing", tags: [])

        expect(described_class.tag_names).to eq(["home", "Pets"])
      end
    end
  end

  describe "sub-chores" do
    let(:parent) {
      create(:chore, created_by_user: user, name: "Projects", reward_pebbles: 5, one_off: false)
    }

    it "takes a recurring item, but never under a sub-chore, a one-off or another household", :aggregate_failures do
      expect(build(:chore, created_by_user: user, parent_chore: parent, one_off: false)).to be_valid

      first_sub = create(:chore, created_by_user: user, parent_chore: parent, one_off: true)
      one_off_parent = create(:chore, created_by_user: user, one_off: true)
      foreign_parent = create(:chore, created_by_user: create(:user), one_off: false)
      [first_sub, one_off_parent, foreign_parent].each do |bad_parent|
        sub = build(:chore, created_by_user: user, parent_chore: bad_parent, one_off: true)
        expect(sub).not_to be_valid
        expect(sub.errors[:parent_chore_id]).to be_present
      end
    end

    describe "cascade archive" do
      it "archives live sub-chores when the parent is archived" do
        sub_a = create(:chore, created_by_user: user, parent_chore: parent, one_off: true)
        sub_b = create(:chore, created_by_user: user, parent_chore: parent, one_off: true)
        parent.update!(archived_at: Time.current)
        expect(sub_a.reload.archived_at).to be_present
        expect(sub_b.reload.archived_at).to be_present
      end
    end

    describe ChoreCompleter, "with sub-chores" do
      let(:sub) { create(:chore, created_by_user: user, parent_chore: parent, one_off: true, reward_pebbles: 3, icon: "🛠️") }

      it "records the leaf as chore_id and denormalizes the parent" do
        result = described_class.new(sub, user).call
        completion = result.completion
        expect(completion.chore_id).to eq(sub.id)
        expect(completion.parent_chore_id).to eq(parent.id)
        expect(completion.paid_pebbles).to eq(3) # sub's reward, not parent's
      end

      it "bubbles up the sub-chore's own hot multiplier into the parent-credited completion" do
        create(:chore_hot_pick, chore: sub, multiplier: 3.0, day_key: ChoreDay.current(user))
        result = described_class.new(sub, user).call
        expect(result.completion.hot_multiplier).to eq(3.0)
        expect(result.completion.paid_pebbles).to eq(9) # 3 * 3.0
        expect(result.completion.metadata["hot_pick"]).to eq(true)
      end

      it "falls back to the parent's hot pick if the sub-chore isn't a hot pick" do
        create(:chore_hot_pick, chore: parent, multiplier: 2.0, day_key: ChoreDay.current(user))
        result = described_class.new(sub, user).call
        expect(result.completion.hot_multiplier).to eq(2.0)
        expect(result.completion.paid_pebbles).to eq(6) # sub.reward (3) * parent's 2.0
      end

      it "inherits the parent's threshold VALUE but keeps the timer per-leaf" do
        parent.update!(threshold_seconds: 6 * 3600)
        base = Time.current
        sub_a = create(:chore, created_by_user: user, parent_chore: parent, one_off: true, reward_pebbles: 3)
        sub_b = create(:chore, created_by_user: user, parent_chore: parent, one_off: true, reward_pebbles: 3)
        travel_to(base) { described_class.new(sub_a, user).call }
        travel_to(base + 3.hours) {
          # Tapping sub_a again inside its 6h window skips — its own timer.
          expect(described_class.new(sub_a, user).call).to be_skipped
          # But sub_b is a different leaf — its own timer hasn't started, so it pays.
          result = described_class.new(sub_b, user).call
          expect(result).not_to be_skipped
          expect(result.completion.paid_pebbles).to eq(3)
        }
      end

      it "day-reset cooldown (parent threshold=-1) applies per leaf" do
        parent.update!(threshold_seconds: Chore::THRESHOLD_DAY_RESET)
        # Both taps have to land on the same CHORE day, which rolls at 4am — so
        # "now" plus three hours is only the same day if you don't run the suite
        # between about 1am and 4am. Pin it to the middle of a day instead.
        base = Time.current.change(hour: 12)
        sub_a = create(:chore, created_by_user: user, parent_chore: parent, one_off: true, reward_pebbles: 3)
        sub_b = create(:chore, created_by_user: user, parent_chore: parent, one_off: true, reward_pebbles: 3)
        travel_to(base) { described_class.new(sub_a, user).call }
        travel_to(base + 3.hours) {
          # Second sub_a tap same day → skipped by its own day-reset cooldown.
          expect(described_class.new(sub_a, user).call).to be_skipped
          # sub_b is untapped today — day-reset is per-leaf, so it still pays.
          expect(described_class.new(sub_b, user).call).not_to be_skipped
        }
      end

      it "advances the PARENT's streak, not a sub-chore-specific one" do
        described_class.new(sub, user).call
        expect(ChoreStreak.find_by(user: user, chore: parent)&.current_streak).to eq(1)
        expect(ChoreStreak.find_by(user: user, chore: sub)).to be_nil
      end

      it "keeps marked_due intact on completion (cleared at next-day rollover instead)" do
        parent.update!(marked_due_at: 1.day.ago)
        sub.update!(marked_due_at: 1.day.ago)
        described_class.new(sub, user).call
        # Sync clear would break the lock-at-4am contract on Today; the
        # ChoreDailyResetWorker handles cleanup.
        expect(parent.reload.marked_due_at).to be_present
        expect(sub.reload.marked_due_at).to be_present
      end
    end

    describe ChoreSerializer, "for sub-chores" do
      let(:sub) { create(:chore, created_by_user: user, parent_chore: parent, one_off: true, reward_pebbles: 3) }

      it "each sub-chore's count is scoped to its own taps; parent rolls up across siblings" do
        sibling = create(:chore, created_by_user: user, parent_chore: parent, one_off: true, reward_pebbles: 3)
        ChoreCompleter.new(sibling, user).call

        ctx = ChoreSerializerContext.for_user(user)
        sub_json = ChoreSerializer.new(sub, viewer: user, ctx: ctx).as_json
        sibling_json = ChoreSerializer.new(sibling, viewer: user, ctx: ctx).as_json
        parent_json = ChoreSerializer.new(parent, viewer: user, ctx: ctx).as_json

        expect(sub_json[:done_count_today]).to eq(0)
        expect(sibling_json[:done_count_today]).to eq(1)
        # Parent's done_count rolls up the sub-mediated completion.
        expect(parent_json[:done_count_today]).to eq(1)
      end

      it "exposes the parent's threshold / sharing_mode and surfaces parent_chore_id" do
        parent.update!(threshold_seconds: 7200, sharing_mode: :household)
        sub.update!(threshold_seconds: nil)
        json = ChoreSerializer.new(sub, viewer: user).as_json
        expect(json[:threshold_seconds]).to eq(7200)
        expect(json[:sharing_mode]).to eq("household")
        expect(json[:parent_chore_id]).to eq(parent.id)
      end

      # The card must show the cooldown the completer will actually
      # enforce. ChoreCompleter resolves `tapped.threshold_seconds.presence
      # || credit.threshold_seconds`, so a sub-chore that carries its own
      # value keeps it — inheriting the parent's here would render "no
      # cooldown" on a sub the completer still gates.
      it "prefers the sub-chore's OWN threshold over the parent's when set" do
        parent.update!(threshold_seconds: nil)
        sub.update!(threshold_seconds: 43_200)
        json = ChoreSerializer.new(sub, viewer: user).as_json
        expect(json[:threshold_seconds]).to eq(43_200)
        expect(json[:cooldown_kind]).to eq(:fixed)
      end

      # The flame has to promise what the tap will pay. ChoreCompleter falls
      # back to the parent's pick for any sub-chore tap, so a sub under a hot
      # parent earns the multiplier whether or not it shows it — and until it
      # showed it, the only card wearing the badge was one the person doesn't
      # tap.
      it "wears the parent's hot multiplier without joining the Hot strip" do
        create(:chore_hot_pick, chore: parent, multiplier: 2.0, day_key: ChoreDay.current(user))

        ctx = ChoreSerializerContext.for_user(user)
        sub_json = ChoreSerializer.new(sub, viewer: user, ctx: ctx).as_json
        parent_json = ChoreSerializer.new(parent, viewer: user, ctx: ctx).as_json

        expect(sub_json[:hot_multiplier]).to eq(2.0)
        expect(sub_json[:hot_pick]).to be(false)
        expect(parent_json[:hot_multiplier]).to eq(2.0)
        expect(parent_json[:hot_pick]).to be(true)
      end

      it "keeps its own hot multiplier when it holds a pick of its own" do
        create(:chore_hot_pick, chore: parent, multiplier: 2.0, day_key: ChoreDay.current(user))
        create(:chore_hot_pick, chore: sub, multiplier: 3.0, day_key: ChoreDay.current(user))

        json = ChoreSerializer.new(sub, viewer: user, ctx: ChoreSerializerContext.for_user(user)).as_json
        expect(json[:hot_multiplier]).to eq(3.0)
        expect(json[:hot_pick]).to be(true)
      end

      it "leaves a chore with no pick anywhere in the family cold" do
        json = ChoreSerializer.new(sub, viewer: user, ctx: ChoreSerializerContext.for_user(user)).as_json
        expect(json[:hot_multiplier]).to be_nil
        expect(json[:hot_pick]).to be(false)
      end

      it "falls through to the parent's day-reset sentinel when the sub has none" do
        parent.update!(threshold_seconds: Chore::THRESHOLD_DAY_RESET)
        sub.update!(threshold_seconds: nil)
        json = ChoreSerializer.new(sub, viewer: user).as_json
        expect(json[:threshold_seconds]).to eq(Chore::THRESHOLD_DAY_RESET)
        expect(json[:cooldown_kind]).to eq(:day_reset)
      end
    end
  end
end
