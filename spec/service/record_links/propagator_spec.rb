require "rails_helper"
require "timeout"

# The Rails replacement for spells 362, 365, 366, 370, 374, 383 and 416.
#
# These pairings run a real household, so the bar is not "works" — it's "does
# what the Arcana version did", including the awkward parts: +/-1-second partner
# matching, a renamed event taking its completion with it, and every write being
# a no-op when the partner already agrees.
#
# The two old uphill rules — completing a chore writing an ActionEvent (363) and
# adding a list item marking a chore due (382) — are gone as GENERAL rules and
# available per pairing, through `reverse`. Both are pinned below: a plain link
# still refuses to run up, and a reverse one runs up and stops. A stored
# chore->event row is still forbidden outright; the uphill event logging reads
# off a reverse event->chore row rather than inverting the cascade's validation.
RSpec.describe RecordLinks::Propagator do
  let(:user)      { User.me }
  let(:household) { user.chore_household }

  def link!(source, source_name, target, target_name, **opts)
    RecordLink.create!({
      user:        user,
      source_kind: source,
      source_name: source_name,
      target_kind: target,
      target_name: target_name,
    }.merge(opts))
  end

  def chore!(name)
    Chore.create!(chore_household: household, created_by_user: user, name: name)
  end

  def list!(name)
    List.create!(name: name).tap { |l| UserList.create!(user: user, list: l, is_owner: true) }
  end

  # A real log through the real notifier, so the whole bus runs rather than the
  # propagator being poked directly.
  def log_event!(name, notes: nil, at: Time.current)
    event = user.action_events.create!(name: name, notes: notes, timestamp: at)
    ActionEventNotifier.notify(user, event, :added)
    event
  end

  def remove_event!(event)
    event.destroy!
    ActionEventNotifier.notify(user, event, :removed)
  end

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(ActionCable.server).to receive(:broadcast)
    allow(ActionEventBroadcastWorker).to receive(:perform_async)
    allow(ChoreBroadcaster).to receive(:broadcast_changes!)
    RecordLink.delete_all
    user.action_events.delete_all
    ChoreCompletion.where(user_id: user.id).delete_all
    Chore.where(chore_household: household).delete_all
    RecordLinks::Guard.reset!
  end

  describe "the cascade only running downhill" do
    it "accepts event -> chore -> agenda -> list item, in that order" do
      expect(link!(:event, "A", :chore, "B")).to be_persisted
      expect(link!(:chore, "B", :agenda, "C")).to be_persisted
      expect(link!(:agenda, "C", :list_item, "D", target_scope: "Todo")).to be_persisted
      expect(link!(:event, "A", :list_item, "E", target_scope: "Todo")).to be_persisted
    end

    # The first two were real rules, and the reason the old pair could chase
    # each other in a circle.
    it "refuses a chore writing an event, a list item touching a chore, and a link to the same kind" do
      [[:chore, :event], [:list_item, :chore], [:chore, :chore]].each do |source, target|
        bad = RecordLink.new(user: user, source_kind: source, source_name: "X", target_kind: target, target_name: "Y")

        expect(bad).not_to be_valid, "#{source} -> #{target}"
      end
    end
  end

  describe "an event completing its chore" do
    let!(:chore) { chore!("Shower") }

    before { link!(:event, "Shower", :chore, "Shower") }

    it "creates the completion when the event is logged" do
      expect { log_event!("Shower") }.to change { chore.chore_completions.count }.by(1)
    end

    it "does nothing for an event that isn't linked" do
      expect { log_event!("Coffee") }.not_to change(ChoreCompletion, :count)
    end

    # The clock IS the join key — there's no foreign key between a completion
    # and its event — so an edit has to be handed the OLD time to find what to
    # move.
    it "moves the completion when the event's time is edited" do
      at = 2.hours.ago.change(usec: 0)
      event = log_event!("Shower", at: at)
      completion = chore.chore_completions.first

      moved = at - 1.hour
      event.update!(timestamp: moved)
      described_class.on_event(user, event, :changed, changes: { "timestamp" => [at, moved] })

      expect(completion.reload.completed_at).to be_within(1.second).of(moved)
      expect(chore.chore_completions.count).to eq(1)
    end

    it "destroys the completion when the event is renamed out of the link" do
      at = 1.hour.ago.change(usec: 0)
      event = log_event!("Shower", at: at)
      expect(chore.chore_completions.count).to eq(1)

      event.update!(name: "Bath")
      described_class.on_event(user, event, :changed, changes: { "name" => %w[Shower Bath] })

      expect(chore.chore_completions.count).to eq(0)
    end

    it "destroys the completion when the event is deleted" do
      event = log_event!("Shower", at: 1.hour.ago.change(usec: 0))
      expect { remove_event!(event) }.to change { chore.chore_completions.count }.by(-1)
    end

    # Idempotence is not an optimisation here; it's half the loop safety.
    it "does not make a second completion for a partner that already agrees" do
      event = log_event!("Shower", at: 1.hour.ago.change(usec: 0))

      3.times { described_class.on_event(user, event, :added) }

      expect(chore.chore_completions.count).to eq(1)
    end

    # The whole point of two independent endpoints.
    it "pairs ends with completely different names" do
      chore!("Focus")
      link!(:event, "D-Amphetamine", :chore, "Focus")

      log_event!("D-Amphetamine")

      expect(Chore.find_by(name: "Focus").chore_completions.count).to eq(1)
    end
  end

  describe "how forgiving the source match is" do
    let!(:chore) { chore!("Cymbalta") }

    # The pairing that was most fragile: it hung on the exact notes string
    # "Duloxetine Hydrochlride 20mg", typo included, so re-typing it any other
    # way missed in silence.
    it "matches a medication by drug name regardless of dosage or spelling" do
      link!(:event, "M", :chore, "Cymbalta", source_scope: "Duloxetine", source_scope_match: :contains)

      log_event!("M", notes: "Duloxetine Hydrochloride 40mg")

      expect(chore.chore_completions.count).to eq(1)
    end

    it "would have missed that same log on an exact match" do
      link!(:event, "M", :chore, "Cymbalta", source_scope: "Duloxetine Hydrochlride 20mg")

      log_event!("M", notes: "Duloxetine Hydrochloride 40mg")

      expect(chore.chore_completions.count).to eq(0)
    end

    it "matches a name prefix" do
      chore!("Focus")
      link!(:event, "D-Amphetamine", :chore, "Focus", source_name_match: :starts_with)

      log_event!("D-Amphetamine 20mg")

      expect(Chore.find_by(name: "Focus").chore_completions.count).to eq(1)
    end

    it "is exact by default, and case-insensitive" do
      link!(:event, "Cymbalta", :chore, "Cymbalta")

      log_event!("cymbalta")
      expect(chore.chore_completions.count).to eq(1)

      log_event!("Cymbalta extra", at: 2.hours.ago)
      expect(chore.chore_completions.count).to eq(1)
    end

    it "still requires the name when a scope is loose" do
      link!(:event, "M", :chore, "Cymbalta", source_scope: "Duloxetine", source_scope_match: :contains)

      log_event!("Vitamin", notes: "Duloxetine 20mg")

      expect(chore.chore_completions.count).to eq(0)
    end
  end

  describe "a notes constraint separating chores that share an event name" do
    let!(:litter) { chore!("Kitty Litter") }
    let!(:food)   { chore!("Refill Fae Food") }

    before do
      link!(:event, "Fae", :chore, "Kitty Litter", source_scope: "Litter")
      link!(:event, "Fae", :chore, "Refill Fae Food", source_scope: "Food")
    end

    it "completes only the chore whose notes match" do
      log_event!("Fae", notes: "Litter")

      expect(litter.chore_completions.count).to eq(1)
      expect(food.chore_completions.count).to eq(0)
    end

    it "completes neither when the notes match no link" do
      log_event!("Fae", notes: "Brushing")

      expect(ChoreCompletion.where(user_id: user.id).count).to eq(0)
    end
  end

  describe "a chore and its list item" do
    let!(:chore) { chore!("Pickup RX") }
    let!(:list)  { list!("Chores") }

    before { link!(:chore, "Pickup RX", :list_item, "Pickup RX", target_scope: "Chores") }

    # Undoing a completion has to put the item back, or the person is left
    # walking it back by hand.
    it "puts the item on when the chore is due, off when completed, and back on undo", :aggregate_failures do
      chore.update!(marked_due_at: Time.current)
      expect(list.reload.list_items.map(&:name)).to include("Pickup RX")

      ChoreCompleter.new(chore.reload, user, at: Time.current).call
      expect(list.reload.list_items.map(&:name)).not_to include("Pickup RX")

      ChoreCompletionUndoer.call(user, chore.chore_completions.first)
      expect(list.reload.list_items.map(&:name)).to include("Pickup RX")
    end

    it "pairs a chore with a differently-named item" do
      chore!("Check Softener Salt")
      link!(:chore, "Check Softener Salt", :list_item, "Check Salt", target_scope: "Chores")

      Chore.find_by(name: "Check Softener Salt").update!(marked_due_at: Time.current)

      expect(list.reload.list_items.map(&:name)).to include("Check Salt")
    end

    # 382 is gone: the list is the bottom of the cascade and nothing runs up
    # from it.
    #
    # Deliberately NOT the "Chores" list, which `ChoreListSync` now mirrors
    # wholesale — an item typed onto THAT one does mark its chore due, by a
    # rule that lives outside RecordLinks entirely. This example is about the
    # cascade staying one-way, so it uses a list the mirror doesn't own.
    it "does NOT touch the chore when the item is added by hand" do
      todo = list!("Todo")
      link!(:chore, "Go get mail", :list_item, "Go get mail", target_scope: "Todo")
      mail = chore!("Go get mail")

      todo.list_items.add("Go get mail")

      expect(mail.reload).not_to be_marked_due
    end
  end

  # The uphill escape hatch. `reverse` ADDS the backwards reading to a row
  # rather than replacing the forwards one — the uniqueness index covers the
  # two endpoints and not this column, so one pairing is one row either way.
  # "Pickup RX" wants both: the chore's item comes off the list when it's done,
  # and the chore comes due when the item goes back on.
  describe "a reverse pairing running uphill" do
    let!(:chore) { chore!("Pickup RX") }
    let!(:list)  { list!("Chores") }
    let!(:other) { list!("Todo") }

    before {
      link!(:chore, "Pickup RX", :list_item, "Pickup RX", target_scope: "Chores", reverse: true)
    }

    # The reason `Add Pickup RX to Chores` was reported broken: spoken adds go
    # through Incantation, which reaches the model rather than either controller.
    it "marks it due for a model-path add, not just a controller one" do
      ListItem.create!(list: list, name: "Pickup RX").notify_arcana(:added)

      expect(chore.reload).to be_marked_due
    end

    it "leaves the chore alone for the same words on a different list" do
      other.list_items.add("Pickup RX")

      expect(chore.reload).not_to be_marked_due
    end

    # Taking something off a list is as often a tidy-up as a claim it was done.
    it "does not unmark the chore when the item is removed" do
      chore.update!(marked_due_at: Time.current)

      list.list_items.remove("Pickup RX")

      expect(chore.reload).to be_marked_due
    end

    it "still carries the completion downhill off the same row" do
      list.list_items.add("Pickup RX")
      expect(chore.reload).to be_marked_due

      ChoreCompleter.new(chore.reload, user, at: Time.current).call

      expect(list.reload.list_items.map(&:name)).not_to include("Pickup RX")
    end

    # item -> chore -> item revisits the item endpoint and stops there. A
    # runaway would be dozens of invocations, or no return at all.
    it "terminates, adding the item exactly once" do
      item_invocations = 0
      allow(::Arcana).to receive(:invoke).and_wrap_original { |orig, *args, **kw|
        item_invocations += 1 if args[1].to_sym == :item
        orig.call(*args, **kw)
      }

      Timeout.timeout(20) { list.list_items.add("Pickup RX") }

      expect(chore.reload).to be_marked_due
      expect(list.reload.list_items.where(name: "Pickup RX").count).to eq(1)
      expect(item_invocations).to be_between(1, 4)
    end

    # The other way in: marking the chore due pushes the item down, and the
    # item must not bounce a second stamp back up.
    it "does not re-stamp a chore that is already due" do
      chore.update!(marked_due_at: 2.hours.ago)
      was = chore.reload.marked_due_at

      Timeout.timeout(20) { list.list_items.add("Pickup RX") }

      expect(chore.reload.marked_due_at).to be_within(1.second).of(was)
    end
  end

  # The uphill half of an event<->chore pairing: `reverse` makes the sync read
  # BOTH ways, so marking the chore done directly logs the event, just as logging
  # the event completes the chore. The downhill half is unchanged.
  describe "a reverse event<->chore pairing running uphill" do
    def complete!(chore, at: Time.current)
      ChoreCompleter.new(chore.reload, user, at: at).call.completion
    end

    describe "a plain 1-to-1 sync" do
      let!(:teeth) { chore!("Teeth") }

      before { link!(:event, "Teeth", :chore, "Teeth", reverse: true) }

      it "completes the chore from the event with no second event logged" do
        log_event!("Teeth")

        expect(user.chore_completions.where(chore_id: teeth.id).count).to eq(1)
        # The uphill half must recognise the event that made the completion and
        # not log a phantom twin of it.
        expect(user.action_events.where(name: "Teeth").count).to eq(1)
      end

      it "takes the event back when the completion is undone" do
        completion = complete!(teeth)
        expect(user.action_events.where(name: "Teeth").count).to eq(1)

        completion.destroy!

        expect(user.action_events.where(name: "Teeth").count).to eq(0)
      end

      it "logs the event when the chore is completed directly, exactly once, and terminates" do
        Timeout.timeout(20) { complete!(teeth) }

        expect(user.chore_completions.where(chore_id: teeth.id).count).to eq(1)
        expect(user.action_events.where(name: "Teeth").count).to eq(1)
      end

      # The event is logged on this account and runs back down; the completion
      # it stands for is the housemate's, so nothing new is made for this one.
      it "pays a chore credited to a housemate once" do
        housemate = create(:user, chore_household: household)
        ChoreCompleter.new(teeth.reload, housemate, at: Time.current, recorded_by: user).call

        expect(user.action_events.where(name: "Teeth").count).to eq(1)
        expect(ChoreCompletion.where(chore_id: teeth.id).pluck(:user_id)).to eq([housemate.id])
      end

      it "stays one-way while the flag is off" do
        RecordLink.where(reverse: true).find_each { |l| l.update!(reverse: false) }

        expect { complete!(teeth) }.not_to(change {
          user.action_events.where(name: "Teeth").count
        })
      end
    end

    # The link's name/scope are MATCH PATTERNS, so logging them verbatim drops
    # whatever the pattern didn't need — the dose a medication carries in its
    # notes. A hearth press has to reproduce what the person actually logs.
    describe "reproducing the real event, not the match pattern" do
      it "carries a medication's dose forward through a contains scope" do
        chore!("Cymbalta")
        link!(:event, "M", :chore, "Cymbalta", source_scope: "Duloxetine", source_scope_match: :contains, reverse: true)
        log_event!("M", notes: "Duloxetine Hydrochlride 30mg", at: 1.day.ago)

        complete!(Chore.find_by(name: "Cymbalta"))

        latest = user.action_events.where(name: "M").order(:timestamp).last
        expect(latest.notes).to eq("Duloxetine Hydrochlride 30mg")
      end

      it "recovers the dose a blank-scope prefix link would otherwise blank out" do
        chore!("Focus")
        link!(:event, "D-Amphetamine", :chore, "Focus", source_name_match: :starts_with, reverse: true)
        log_event!("D-Amphetamine", notes: "20mg", at: 1.day.ago)

        complete!(Chore.find_by(name: "Focus"))

        latest = user.action_events.where(name: "D-Amphetamine").order(:timestamp).last
        expect(latest.notes).to eq("20mg")
      end

      it "falls back to the link's own words when nothing has been logged yet" do
        chore!("Cymbalta")
        link!(:event, "M", :chore, "Cymbalta", source_scope: "Duloxetine", source_scope_match: :contains, reverse: true)

        complete!(Chore.find_by(name: "Cymbalta"))

        event = user.action_events.where(name: "M").order(:timestamp).last
        expect(event.notes).to eq("Duloxetine")
      end
    end

    # Several events reach one chore (Whisper: Nap/Sleep/Down -> Puppy Down).
    # Completing it once must log ONE event, not one per pairing.
    it "logs a single event for a chore several events can complete" do
      chore!("Puppy Down")
      link!(:event, "Nap", :chore, "Puppy Down", reverse: true)
      link!(:event, "Sleep", :chore, "Puppy Down", reverse: true)

      complete!(Chore.find_by(name: "Puppy Down"))

      expect(user.action_events.where(name: %w[Nap Sleep]).count).to eq(1)
    end

    # One event name completes several chores ("Chore" -> mail AND trash), so it
    # can't round-trip: logging it on one completion would tick the others.
    it "leaves a shared, fan-out event one-way" do
      mail = chore!("Go get mail")
      chore!("Take trash cans out")
      link!(:event, "Chore", :chore, "Go get mail", reverse: true)
      link!(:event, "Chore", :chore, "Take trash cans out", reverse: true)

      expect { complete!(mail) }.not_to(change {
        user.action_events.where(name: "Chore").count
      })
    end

    # The ambiguous ones: the event is always logged on completion (we know who
    # did it), and the "who did it?" summons only fires when the event is logged on
    # its own.
    describe "an ask_who pairing" do
      let!(:litter) { chore!("Kitty Litter") }

      before {
        link!(:event, "Fae", :chore, "Kitty Litter", reverse: true, ask_who: true)
      }

      it "logs the event on a direct completion without asking who" do
        expect { complete!(litter) }.to change {
          user.action_events.where(name: "Fae").count
        }.by(1)
        expect(user.summonses.count).to eq(0)
      end

      it "still asks who when the event is logged on its own" do
        expect { log_event!("Fae") }.to change { user.summonses.count }.by(1)
      end

      describe "marked done by a housemate" do
        let(:housemate) { create(:user).tap { |u| ChoreHouseholdMembership.create!(chore_household: household, user: u) } }

        it "logs the event on the account the pairing belongs to, without asking who" do
          litter.update!(sharing_mode: :household)
          at = 5.minutes.ago.change(usec: 0)
          ChoreCompleter.new(litter.reload, housemate, at: at).call

          expect(user.action_events.where(name: "Fae").sole.timestamp).to eq(at)
          expect(housemate.action_events.count).to eq(0)
          expect(user.summonses.count).to eq(0)
        end
      end

      # Pressed on a hearth that asks who did it: done by nobody yet, and done.
      describe "pressed on a hearth that asks who did it" do
        let(:housemate) { create(:user).tap { |u| ChoreHouseholdMembership.create!(chore_household: household, user: u) } }
        let(:pressed_at) { 10.minutes.ago.change(usec: 0) }
        let!(:summons) { ChoreWhoDidIt.ask!(user, litter.reload, at: pressed_at) }

        def answer!(at)
          RecordLinks::Guard.reset!
          summons.update!(response: { "Who did it?" => housemate.username, "When?" => at.iso8601 })
          ::Arcana::Casting.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))
        end

        it "logs the event at the press, before anyone answers" do
          expect(user.action_events.where(name: "Fae").sole.timestamp).to eq(pressed_at)
          expect(user.summonses.count).to eq(1)
        end

        it "keeps the one event when the answer lands on the press time" do
          answer!(pressed_at)

          expect(user.action_events.where(name: "Fae").count).to eq(1)
          expect(litter.reload.chore_completions.sole.user_id).to eq(housemate.id)
        end

        it "moves the event to an answered time instead of logging another" do
          answered = 1.hour.ago.change(usec: 0)
          answer!(answered)

          expect(user.action_events.where(name: "Fae").sole.timestamp).to eq(answered)
        end

        it "takes the event back when the press is undone" do
          ChoreCompletionUndoer.call(user, ChoreCompletion.find(summons.params["completion_id"]))

          expect(user.action_events.where(name: "Fae").count).to eq(0)
          expect(Summons.exists?(summons.id)).to be(false)
        end
      end
    end
  end

  # A completion recorded for somebody else still has to run the RECORDER's
  # links. Prod, 04 Sep: "Pickup RX" credited to a housemate invoked them
  # at her, she owns no links, and the item sat on the Chores list.
  describe "a chore marked done on somebody else's behalf" do
    let(:housemate) { create(:user, chore_household: household) }
    let!(:chore)    { chore!("Pickup RX") }
    let!(:list)     { list!("Chores") }

    before {
      link!(:chore, "Pickup RX", :list_item, "Pickup RX", target_scope: "Chores")
      chore.update!(sharing_mode: :personal, marked_due_at: Time.current)
      expect(list.reload.list_items.map(&:name)).to include("Pickup RX")
    }

    it "takes the item off the list" do
      ChoreCompleter.new(chore.reload, housemate, at: Time.current, recorded_by: user).call

      expect(list.reload.list_items.map(&:name)).not_to include("Pickup RX")
    end

    it "leaves the item alone when nobody records it for them" do
      ChoreCompleter.new(chore.reload, housemate, at: Time.current).call

      expect(list.reload.list_items.map(&:name)).to include("Pickup RX")
    end
  end

  describe "a chore and its agenda task" do
    let!(:agenda) { Agenda.create!(user: user, name: "Mine") }
    let!(:chore)  { chore!("Shower") }

    before { link!(:chore, "Shower", :agenda, "Shower") }

    def agenda_item!(name, at:, completed: nil)
      agenda.agenda_items.create!(name: name, start_at: at, kind: :task, completed_at: completed)
    end

    it "ticks off today's matching task when the chore is completed" do
      item = agenda_item!("Shower", at: Time.current.change(hour: 9))

      ChoreCompleter.new(chore, user, at: Time.current).call

      expect(item.reload.completed_at).to be_present
    end

    it "un-ticks it when the completion is undone" do
      item = agenda_item!("Shower", at: Time.current.change(hour: 9))
      ChoreCompleter.new(chore, user, at: Time.current).call
      expect(item.reload.completed_at).to be_present

      ChoreCompletionUndoer.call(user, chore.chore_completions.first)

      expect(item.reload.completed_at).to be_nil
    end
  end

  describe "an event reaching the agenda directly (was spells 370 and 374)" do
    let!(:agenda) { Agenda.create!(user: user, name: "Mine") }

    before { link!(:event, "D-Amphetamine", :agenda, "Focus") }

    def agenda_item!(name, at:)
      agenda.agenda_items.create!(name: name, start_at: at, kind: :task)
    end

    it "ticks off today's matching item, skipping the chore rung entirely" do
      item = agenda_item!("Focus", at: Time.current.change(hour: 9))

      log_event!("D-Amphetamine")

      expect(item.reload.completed_at).to be_present
    end

    it "leaves an item with a different name alone" do
      item = agenda_item!("Something else", at: Time.current.change(hour: 9))

      log_event!("D-Amphetamine")

      expect(item.reload.completed_at).to be_nil
    end

    it "reaches a renamed formulation when the link matches loosely" do
      RecordLink.find_by(source_name: "D-Amphetamine").update!(source_name_match: :starts_with)
      item = agenda_item!("Focus", at: Time.current.change(hour: 9))

      log_event!("D-AmphetamineXR")

      expect(item.reload.completed_at).to be_present
    end

    it "leaves a matching item on another day alone" do
      item = agenda_item!("Focus", at: 3.days.from_now.change(hour: 9))

      log_event!("D-Amphetamine")

      expect(item.reload.completed_at).to be_nil
    end

    # `overdue` sweeps items left undone on earlier days as well as today's.
    it "reaches back for overdue items when the link says so" do
      link!(:event, "Shower", :agenda, "Shower", target_scope: "overdue")
      item = agenda_item!("Shower", at: 3.days.ago.change(hour: 9))

      log_event!("Shower")

      expect(item.reload.completed_at).to be_present
    end
  end

  describe "a full cascade" do
    let!(:chore)  { chore!("Shower") }
    let!(:list)   { list!("Chores") }
    let!(:agenda) { Agenda.create!(user: user, name: "Mine") }

    it "runs event -> chore -> agenda and list item in one go" do
      link!(:event, "Shower", :chore, "Shower")
      link!(:chore, "Shower", :agenda, "Shower")
      link!(:chore, "Shower", :list_item, "Shower", target_scope: "Chores")
      chore.update!(marked_due_at: Time.current)
      task = agenda.agenda_items.create!(name: "Shower", start_at: Time.current.change(hour: 9), kind: :task)
      expect(list.reload.list_items.map(&:name)).to include("Shower")

      Timeout.timeout(10) { log_event!("Shower") }

      expect(chore.reload.chore_completions.count).to eq(1)
      expect(task.reload.completed_at).to be_present
      expect(list.reload.list_items.map(&:name)).not_to include("Shower")
    end

    # Downhill-only means there is no cycle to break, but the guard still has to
    # hold: a chore marked due adds an item, and nothing comes back up from it,
    # however many times it is re-marked.
    it "terminates rather than circling, adding the item once" do
      link!(:chore, "Pickup RX", :list_item, "Pickup RX", target_scope: "Chores")
      c = chore!("Pickup RX")

      Timeout.timeout(10) { 3.times { c.update!(marked_due_at: Time.current) } }

      expect(list.reload.list_items.where(name: "Pickup RX").count).to eq(1)
    end
  end

  describe "ask_who" do
    let!(:chore) { chore!("Puppy Down") }
    let!(:partner) {
      create(:user).tap { |u|
        ChoreHouseholdMembership.create!(chore_household: household, user: u)
      }
    }

    # Three links into ONE chore, as in prod (record_links 21-23): the button
    # says `Nap`, `Sleep` or `Down` and all three mean the puppy went down.
    # Which one it came through is what separates a correction from a repeat.
    before do
      Summons.where(user_id: user.id).delete_all
      link!(:event, "Whisper", :chore, "Puppy Down", source_scope: "Down", ask_who: true)
      link!(:event, "Whisper", :chore, "Puppy Down", source_scope: "Nap", ask_who: true)
      link!(:event, "Whisper", :chore, "Puppy Down", source_scope: "Sleep", ask_who: true)
    end

    def answer!(summons, who, at)
      RecordLinks::Guard.reset!
      summons.update!(response: { "Who did it?" => who, "When?" => at.iso8601 })
      ::Arcana::Casting.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))
    end

    # The button that logged it may be on a wall everybody uses, so it can't
    # say who - but the work happened. Done now, credited to nobody, and asked.
    it "marks it done for nobody and asks who, with a chip per person in their own color", :aggregate_failures do
      expect { log_event!("Whisper", notes: "Down") }.to change { user.summonses.count }.by(1)

      completion = chore.chore_completions.sole
      expect(completion.anonymous).to be(true)
      expect(completion.paid_pebbles.to_i).to eq(0)
      expect(user.summonses.last.params["completion_id"]).to eq(completion.id)

      who = user.summonses.last.options.first
      expect(who).to include("type" => "chips", "question" => "Who did it?")
      expect(who["choices"]).to contain_exactly(user.username, partner.username)
      expect(who["colors"]).to eq(SummonsChips.colors(who["choices"]))
    end

    it "hands the stand-in to whoever is named, paid like any other" do
      log_event!("Whisper", notes: "Down")
      at = 1.hour.ago.change(usec: 0)

      answer!(user.summonses.last, partner.username, at)

      completion = chore.reload.chore_completions.sole
      expect(completion.anonymous).to be(false)
      expect(completion.user_id).to eq(partner.id)
      expect(completion.completed_at).to eq(at)
    end

    # Undone before anyone answered: there's no doing left to ask about.
    it "takes the question back when the stand-in is undone" do
      log_event!("Whisper", notes: "Down")
      stand_in = chore.chore_completions.sole

      ChoreCompletionUndoer.call(user, stand_in)

      expect(Summons.where(user_id: user.id).where("params->>'completion_id' = ?", stand_in.id.to_s)).to be_empty
    end

    # The answer replaces the stand-in, and that mustn't count as an undo.
    it "keeps the answered question when its stand-in gives way" do
      log_event!("Whisper", notes: "Down")
      summons = user.summonses.last

      answer!(summons, partner.username, 1.hour.ago.change(usec: 0))

      expect(Summons.exists?(summons.id)).to be(true)
    end

    it "leaves it done for nobody when the question is never answered" do
      log_event!("Whisper", notes: "Down")
      user.summonses.last.destroy!

      expect(chore.reload.chore_completions.sole.anonymous).to be(true)
    end

    it "asks once per event, not once per delivery" do
      event = log_event!("Whisper", notes: "Down")
      RecordLinks::Guard.reset!
      described_class.on_event(user, event, :added)

      expect(user.summonses.count).to eq(1)
    end

    it "asks only its owner, who and when, when the chore has no settings of its own" do
      log_event!("Whisper", notes: "Down")

      expect(partner.summonses).to be_empty
      expect(user.summonses.sole.options.pluck("question")).to eq(["Who did it?", "When?"])
    end

    describe "a chore that asks the whole household more than who" do
      let!(:fed) {
        chore!("Puppy Fed").tap { |c|
          c.update!(who_did_it: {
            ask:       :household,
            questions: [
              { key: :food, question: "What did she eat?" },
              { key: :amount, question: "How much?" },
            ],
          })
        }
      }

      before do
        Summons.where(user_id: partner.id).delete_all
        link!(:event, "Whisper", :chore, "Puppy Fed", source_scope: "Fed", ask_who: true)
      end

      def copies
        Summons.where("params->>'chore_name' = ?", "Puppy Fed").where(user_id: [user.id, partner.id])
      end

      def answer_as!(person, summons, response)
        RecordLinks::Guard.reset!
        summons.update!(response: response)
        ::Arcana::Casting.invoke(person, :summons, summons.with_arcana_attrs(status: :complete))
      end

      it "asks each person their own copy, with the chore's questions after who and when", :aggregate_failures do
        event = log_event!("Whisper", notes: "Fed")

        expect(copies.pluck(:user_id)).to contain_exactly(user.id, partner.id)
        copies.each { |summons|
          expect(summons.params).to include("event_id" => event.id, "asked_for" => user.id)
          expect(summons.options.pluck("question")).to eq(["Who did it?", "When?", "What did she eat?", "How much?"])
          expect(summons.options.last(2).pluck("type")).to eq(%w[text text])
        }
        expect(fed.chore_completions.sole.anonymous).to be(true)
      end

      it "settles it on the first answer, from anyone, and keeps what she ate on the event", :aggregate_failures do
        event = log_event!("Whisper", notes: "Fed")
        at = 30.minutes.ago.change(usec: 0)
        mine = user.summonses.sole

        answer_as!(partner, partner.summonses.sole, {
          "Who did it?"       => partner.username,
          "When?"             => at.iso8601,
          "What did she eat?" => " Kibble ",
          "How much?"         => "1 cup",
        })

        completion = fed.reload.chore_completions.sole
        expect(completion).to have_attributes(anonymous: false, user_id: partner.id, completed_at: at)
        expect(event.reload.timestamp).to eq(at)
        expect(event.data).to eq("food" => "Kibble", "amount" => "1 cup")
        expect(Summons.exists?(mine.id)).to be(false)
        expect(partner.summonses.sole.response).to be_present
      end

      it "shows the answer, and who gave it, on the other person's form", :aggregate_failures do
        allow(WebPushNotifications).to receive(:send_to_familiar)
        user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
        partner.conversations.create!(mode: :familiar, name: "Moss", last_message_at: Time.current)
        log_event!("Whisper", notes: "Fed")
        mine = Familiar::SummonsDelivery.open_forms(user, user.summonses.sole.id).sole
        fields = mine.buttons
        at = 30.minutes.ago.change(sec: 0)

        answer_as!(partner, partner.summonses.sole, {
          "Who did it?"       => partner.username,
          "When?"             => at.in_time_zone(partner.timezone).strftime("%Y-%m-%dT%H:%M"),
          "What did she eat?" => "Kibble",
          "How much?"         => "1 cup",
        })

        form = mine.message.reload.metadata["form"]
        values = form["fields"].to_h { |field| [field["key"], field["value"]] }
        expect(form["receipt"]).not_to eq(Familiar::SummonsDelivery::DISCARDED)
        expect(form["receipt"]).to include(partner.username)
        expect(form["fields"]).not_to eq(fields)
        expect(values).to include(
          "Who did it?"       => partner.username,
          "When?"             => at.in_time_zone(user.timezone).strftime("%Y-%m-%dT%H:%M"),
          "What did she eat?" => "Kibble",
          "How much?"         => "1 cup",
        )
      end

      it "starts a question marked to prefill on the last answer anyone gave it", :aggregate_failures do
        fed.update!(who_did_it: fed.who_did_it.merge(
          "questions" => [
            { key: :food, question: "What did she eat?", prefill: :last },
            { key: :amount, question: "How much?" },
          ],
        ))
        log_event!("Whisper", notes: "Fed")
        answer_as!(partner, partner.summonses.sole, {
          "Who did it?"       => partner.username,
          "When?"             => 5.minutes.ago.iso8601,
          "What did she eat?" => "Freshpet bits",
          "How much?"         => "1/2 cup",
        })

        log_event!("Whisper", notes: "Fed")

        defaults = user.summonses.unanswered.sole.options.to_h { |option| [option["question"], option["default"]] }
        expect(defaults["What did she eat?"]).to eq("Freshpet bits")
        expect(defaults["How much?"]).to be_nil
      end

      it "leaves the event's data alone when the extra questions are left empty" do
        event = log_event!("Whisper", notes: "Fed")

        answer_as!(user, user.summonses.sole, {
          "Who did it?"       => user.username,
          "When?"             => 5.minutes.ago.iso8601,
          "What did she eat?" => "",
        })

        expect(event.reload.data).to be_nil
        expect(fed.reload.chore_completions.sole.user_id).to eq(user.id)
      end

      it "takes every copy back when the stand-in is undone" do
        log_event!("Whisper", notes: "Fed")

        ChoreCompletionUndoer.call(user, fed.chore_completions.sole)

        expect(copies).to be_empty
      end

      it "asks only the people named, when it names them" do
        third = create(:user).tap { |u| ChoreHouseholdMembership.create!(chore_household: household, user: u) }
        outsider = create(:user)
        fed.update!(who_did_it: fed.who_did_it.merge("ask" => [partner.id, outsider.id]))

        log_event!("Whisper", notes: "Fed")

        expect(copies.pluck(:user_id)).to contain_exactly(user.id, partner.id)
        expect(third.summonses).to be_empty
      end
    end

    describe "a split chore that takes the asker as the doer, asking only what went in" do
      let!(:laundry) {
        chore!("Laundry").tap { |c|
          c.update!(who_did_it: {
            questions: [
              {
                key:      :washed,
                question: "What was washed?",
                type:     :choices,
                choices:  %w[Clothes Rags Towel Robe Sheets],
                selected: %w[Clothes],
              },
              { key: :washed_other, question: "Other" },
            ],
            shortcuts: [partner.first_name],
            assume:    true,
          })
        }
      }
      # Each person's half carries the chore's name too, and the event can
      # land on either one.
      let!(:mine) { half!(user) }
      let!(:theirs) { half!(partner) }

      def half!(person)
        Chore.create!(
          chore_household:  household,
          created_by_user:  user,
          name:             "Laundry",
          parent_chore:     laundry,
          assigned_to_user: person,
        )
      end

      before { link!(:event, "Laundry", :chore, "Laundry", ask_who: true) }

      def done
        ChoreCompletion.where(chore_id: [laundry.id, mine.id, theirs.id], anonymous: false)
      end

      def stand_in
        ChoreCompletion.find_by(chore_id: [laundry.id, mine.id, theirs.id], anonymous: true)
      end

      def laundry_event
        user.action_events.find_by!(name: "Laundry")
      end

      # The question as the familiar posts it, once the load has been logged.
      def form
        allow(WebPushNotifications).to receive(:send_to_familiar)
        user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
        log_event!("Laundry")
        RecordLinks::Guard.reset!
        Familiar::SummonsDelivery.open_forms(user, user.summonses.sole.id).sole
      end

      def button(action, label)
        action.message.metadata.dig("form", "actions").find { |b| b["label"] == label }
      end

      it "asks what went in, with Clothes ticked, and a housemate button", :aggregate_failures do
        log_event!("Laundry")

        summons = user.summonses.sole
        options = summons.options.index_by { |option| option["question"] }
        expect(summons.question).to eq("Laundry")
        expect(options["What was washed?"]).to include(
          "type"     => "choices",
          "choices"  => %w[Clothes Rags Towel Robe Sheets],
          "selected" => %w[Clothes],
        )
        expect(options["Other"]["type"]).to eq("text")
        expect(options["Who did it?"]).to include("type" => "hidden", "default" => user.username)
        expect(options["Who did it?"]["shortcuts"]).to eq(
          [{ "label" => partner.first_name, "value" => partner.username }],
        )
      end

      it "keeps what was ticked and written on the event", :aggregate_failures do
        event = log_event!("Laundry")

        summons = user.summonses.sole
        RecordLinks::Guard.reset!
        summons.update!(response: {
          "Who did it?"      => user.username,
          "When?"            => 5.minutes.ago.iso8601,
          "What was washed?" => %w[Clothes Sheets],
          "Other"            => " Rug ",
        })
        ::Arcana::Casting.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))

        expect(event.reload.data).to eq("washed" => %w[Clothes Sheets], "washed_other" => "Rug")
        expect(done.sole).to have_attributes(user_id: user.id, chore_id: mine.id)
      end

      it "credits the housemate's own half when they're named" do
        log_event!("Laundry")

        answer!(user.summonses.sole, partner.username, 5.minutes.ago.change(usec: 0))

        expect(done.sole).to have_attributes(user_id: partner.id, chore_id: theirs.id)
      end

      it "credits the asker when the form is sent with what went in", :aggregate_failures do
        action = form

        result = Familiar::FormAction.submit!(
          action,
          values: { "What was washed?" => %w[Clothes Towel], "Other" => "" },
          key:    button(action, "Send it")["key"],
        )

        expect(result[:ok]).to be(true)
        expect(done.sole).to have_attributes(user_id: user.id, chore_id: mine.id)
        expect(laundry_event.data).to eq("washed" => %w[Clothes Towel])
      end

      it "credits the housemate from their button, recording nothing else", :aggregate_failures do
        action = form
        chelsea = button(action, partner.first_name)
        at = stand_in.completed_at

        result = Familiar::FormAction.submit!(action, values: chelsea["values"], key: chelsea["key"])

        expect(result[:ok]).to be(true)
        expect(done.sole).to have_attributes(
          user_id:      partner.id,
          chore_id:     theirs.id,
          completed_at: at,
        )
        expect(laundry_event.data).to be_nil
      end

      it "credits nobody a shortcut doesn't offer" do
        action = form
        third = create(:user)
        ChoreHouseholdMembership.create!(chore_household: household, user: third)

        Familiar::FormAction.submit!(action, values: { "Who did it?" => third.username }, key: :submit)

        expect(done.sole.user_id).to eq(user.id)
      end

      it "leaves it done by nobody when skipped", :aggregate_failures do
        action = form

        result = Familiar::FormAction.submit!(action, values: {}, key: button(action, "Skip")["key"])

        expect(result[:ok]).to be(true)
        expect(done).to be_empty
        expect(stand_in).to be_present
      end
    end

    describe "a hearth press for a chore that asks the whole household" do
      let!(:fed) { chore!("Puppy Fed").tap { |c| c.update!(who_did_it: { ask: :household }) } }

      before do
        Summons.where(user_id: partner.id).delete_all
        link!(:event, "Whisper", :chore, "Puppy Fed", source_scope: "Fed", ask_who: true, reverse: true)
      end

      it "logs one event, and every copy points at it" do
        summons = ChoreWhoDidIt.ask!(user, fed, at: Time.current)

        event = user.action_events.sole
        copies = Summons.where("params->>'completion_id' = ?", summons.params["completion_id"].to_s)
        expect(copies.map { |p| p.params["event_id"] }).to eq([event.id, event.id])
      end

      it "keeps the event when someone else answers" do
        ChoreWhoDidIt.ask!(user, fed, at: Time.current)
        event = user.action_events.sole

        summons = partner.summonses.sole
        RecordLinks::Guard.reset!
        summons.update!(response: { "Who did it?" => partner.username, "When?" => 1.minute.ago.iso8601 })
        ::Arcana::Casting.invoke(partner, :summons, summons.with_arcana_attrs(status: :complete))

        expect(ActionEvent.exists?(event.id)).to be(true)
        expect(user.summonses.unanswered).to be_empty
      end
    end

    # Prod, 26 Aug 22:00: two Whisper events nineteen seconds apart, 51790 and
    # 51791, put up two identical `Who did: Puppy Down?` forms. It was one press
    # for a nap corrected by a hold for sleep - the intended way to fix it - and
    # the device sends the same nameless event either way, so nothing downstream
    # can tell a correction from a second bedtime. He skipped one and answered
    # the other.
    describe "a second event while the first question is still open" do
      it "does not ask again when a nap is upgraded to sleep" do
        log_event!("Whisper", notes: "Nap")
        RecordLinks::Guard.reset!

        expect { log_event!("Whisper", notes: "Sleep") }.not_to(change { user.summonses.count })
      end

      # The correction goes the other way just as often - a hold read as sleep
      # when it was only a nap.
      it "does not ask again when sleep is corrected to a nap" do
        log_event!("Whisper", notes: "Sleep")
        RecordLinks::Guard.reset!

        expect { log_event!("Whisper", notes: "Nap") }.not_to(change { user.summonses.count })
      end

      # THE POINT OF THE SCOPE CHECK. There can be more than one nap in an
      # afternoon, and a second one is a second doing no matter how soon it
      # lands. Debouncing on the chore alone silently ate it.
      it "asks again for a second nap however close together" do
        log_event!("Whisper", notes: "Nap")
        RecordLinks::Guard.reset!

        expect { log_event!("Whisper", notes: "Nap") }.to change { user.summonses.count }.by(1)
      end

      # Answering either one writes the same completion, so nothing is lost by
      # only asking once.
      it "still writes the completion off the question it did ask" do
        log_event!("Whisper", notes: "Nap")
        RecordLinks::Guard.reset!
        log_event!("Whisper", notes: "Sleep")
        answer!(user.summonses.last, user.username, 1.hour.ago.change(usec: 0))

        expect(chore.reload.chore_completions.count).to eq(1)
      end

      it "asks again once the open one has been answered" do
        log_event!("Whisper", notes: "Nap")
        answer!(user.summonses.last, user.username, 1.hour.ago.change(usec: 0))

        expect { log_event!("Whisper", notes: "Sleep") }.to change { user.summonses.count }.by(1)
      end

      # A question left sitting unanswered must not swallow tomorrow's - and
      # since the window is measured between the EVENTS, this is also the case
      # where two genuinely distant doings arrive in the same instant. Both
      # summons get made now; only the event times say they are separate.
      it "asks again for a doing well after the window" do
        log_event!("Whisper", notes: "Nap", at: 3.hours.ago)
        RecordLinks::Guard.reset!

        expect { log_event!("Whisper", notes: "Sleep") }.to change { user.summonses.count }.by(1)
      end

      # Prod, 31 Aug 22:00: events 51933 and 51934 fifty seconds apart, but the
      # second did not reach the database until 22:21:52 - so the summons were
      # 21m42s apart and a guard measuring summons time asked twice about one
      # bedtime. The events are what have to be close together.
      #
      # The backdated `created_at` IS the delivery gap: it puts the open summons
      # outside a 15-minute window on summons time while its event stays a
      # minute away from the one arriving now.
      it "does not ask twice when the second event arrives late" do
        log_event!("Whisper", notes: "Nap", at: 22.minutes.ago)
        user.summonses.last.update!(created_at: 22.minutes.ago)
        RecordLinks::Guard.reset!

        expect {
          log_event!("Whisper", notes: "Sleep", at: 21.minutes.ago)
        }.not_to(change { user.summonses.count })
      end

      # The open summons' event is gone - prod destroyed 51934 - so there is no
      # timestamp to compare and it falls back to when the summons was made. The
      # scope survives on the summons, which is why it is stored there.
      it "still suppresses when the earlier event has been deleted" do
        event = log_event!("Whisper", notes: "Nap")
        RecordLinks::Guard.reset!
        event.destroy!

        expect { log_event!("Whisper", notes: "Sleep") }.not_to(change { user.summonses.count })
      end

      # Nothing to compare on, so it asks. Silence about a real second doing is
      # the worse of the two mistakes.
      it "asks again when the open question predates the stored scope" do
        log_event!("Whisper", notes: "Nap")
        summons = user.summonses.last
        summons.update!(params: summons.params.to_h.except("scope", :scope))
        user.action_events.find(summons.params["event_id"]).destroy!
        RecordLinks::Guard.reset!

        expect { log_event!("Whisper", notes: "Sleep") }.to change { user.summonses.count }.by(1)
      end

      it "leaves a question about a DIFFERENT chore alone" do
        chore!("Puppy Up")
        link!(:event, "Whisper", :chore, "Puppy Up", source_scope: "Up", ask_who: true)
        log_event!("Whisper", notes: "Down")
        RecordLinks::Guard.reset!

        expect { log_event!("Whisper", notes: "Up") }.to change { user.summonses.count }.by(1)
      end
    end

    # `datetime-local` renders an EMPTY box for a value it can't read, and an
    # offset on the end is enough to make it unreadable. The question arrives
    # with the time already rubbed off it, which is worse than not defaulting.
    it "defaults When to the event's local time, in the format the input reads" do
      at = Time.utc(2026, 8, 6, 19, 44)
      log_event!("Whisper", notes: "Down", at: at)

      when_field = user.summonses.last.options.find { |o| o["question"] == "When?" }
      expect(when_field["default"]).to eq(at.in_time_zone(user.timezone).strftime("%Y-%m-%dT%H:%M"))
      expect(when_field["default"]).to match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}\z/)
    end

    it "completes for whoever was named when the answer comes back" do
      log_event!("Whisper", notes: "Down")
      summons = user.summonses.last
      at = 1.hour.ago.change(usec: 0)

      summons.update!(response: { "Who did it?" => user.username, "When?" => at.iso8601 })
      ::Arcana::Casting.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))

      expect(chore.reload.chore_completions.count).to eq(1)
    end

    it "credits a household member who isn't the person the links belong to" do
      log_event!("Whisper", notes: "Down")
      at = 1.hour.ago.change(usec: 0)

      answer!(user.summonses.last, partner.username, at)

      expect(chore.reload.chore_completions.count).to eq(1)
      expect(chore.chore_completions.first.user_id).to eq(partner.id)
    end

    # One answer, one puppy, one payout — however many times the bus says so.
    # The row it has to notice is credited to whoever was NAMED, which is why
    # this can't go through the user-scoped `completion_partner`.
    it "logs once when the same answer is delivered twice" do
      log_event!("Whisper", notes: "Down")
      summons = user.summonses.last
      at = 1.hour.ago.change(usec: 0)

      answer!(summons, partner.username, at)
      answer!(summons, partner.username, at)

      expect(chore.reload.chore_completions.count).to eq(1)
    end

    # Under Arcana this branch DESTROYED the event, to undo a completion 362 had
    # already made from the same log. One row per pairing means there's nothing
    # to undo.
    it "keeps the event and stamps it with the answered time" do
      event = log_event!("Whisper", notes: "Down")
      summons = user.summonses.last
      at = 3.hours.ago.change(usec: 0)

      summons.update!(response: { "Who did it?" => user.username, "When?" => at.iso8601 })
      ::Arcana::Casting.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))

      expect(ActionEvent.find_by(id: event.id)).to be_present
      expect(event.reload.timestamp).to be_within(1.second).of(at)
    end

    # A completion logs through the lowest-id pairing, here `Down`, so the answer
    # about a nap must still find the Nap as the event already on record.
    describe "when the pairings run both ways" do
      before { RecordLink.find_each { |link| link.update!(reverse: true) } }

      it "logs nothing beside the nap the answer was about", :aggregate_failures do
        log_event!("Whisper", notes: "Nap")
        answer!(user.summonses.last, partner.username, 1.hour.ago.change(usec: 0))

        expect(user.action_events.where(name: "Whisper").pluck(:notes)).to eq(["Nap"])
        expect(chore.reload.chore_completions.pluck(:user_id)).to eq([partner.id])
      end
    end
  end

  describe "scoping and resilience" do
    it "does not run another person's links" do
      other = create(:user)
      RecordLink.create!(
        user: other, source_kind: :event, source_name: "Shower",
        target_kind: :chore, target_name: "Shower"
      )
      chore!("Shower")

      expect { log_event!("Shower") }.not_to change(ChoreCompletion, :count)
    end

    it "skips a disabled link" do
      chore!("Shower")
      link!(:event, "Shower", :chore, "Shower").update!(enabled: false)

      expect { log_event!("Shower") }.not_to change(ChoreCompletion, :count)
    end

    it "does not take down the trigger that fired it" do
      chore!("Shower")
      link!(:event, "Shower", :chore, "Shower")
      allow(ChoreCompleter).to receive(:new).and_raise("boom")

      expect { log_event!("Shower") }.not_to raise_error
      expect(user.action_events.where(name: "Shower")).to exist
    end

    it "shrugs off a link pointing at a chore that no longer exists" do
      link!(:event, "Ghost", :chore, "Deleted Chore")

      expect { log_event!("Ghost") }.not_to raise_error
    end

    it "shrugs off a link pointing at a list that no longer exists" do
      c = chore!("Pickup RX")
      link!(:chore, "Pickup RX", :list_item, "Pickup RX", target_scope: "Gone")

      expect { c.update!(marked_due_at: Time.current) }.not_to raise_error
    end
  end

  describe "an end pointing at nothing" do
    # Not an error anywhere — the link simply never fires — which is why the
    # manager has to ask and say so out loud.
    it "reports a missing chore or list, and is quiet when both ends resolve" do
      expect(link!(:event, "Ghost", :chore, "Nonexistent Chore").broken_ends).to include(/no chore called/)

      chore!("Real Chore")
      link = link!(:chore, "Real Chore", :list_item, "Thing", target_scope: "No Such List")
      expect(link.broken_ends).to include(/no list called/)

      list!("Chores")
      link = link!(:chore, "Real Chore", :list_item, "Thing", target_scope: "Chores")
      expect(link.broken_ends).to be_empty
    end
  end
end
