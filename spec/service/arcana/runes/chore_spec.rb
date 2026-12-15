require "rails_helper"

RSpec.describe Arcana::Runes::Chore, type: :service do
  let(:user) { create(:user) }
  let!(:vitamins) { create(:chore, created_by_user: user, name: "Vitamins", reward_pebbles: 1) }
  let!(:floss) { create(:chore, created_by_user: user, name: "Floss", reward_pebbles: 1) }

  # Minimal casting double — `@casting.user` is the only contract this module
  # leans on, so a double stands in for the full casting.
  let(:casting_stub) { instance_double("Arcana::Casting", user: user, ctx: nil) }
  subject(:methods) { described_class.new(casting_stub) }

  # `transmute` is how every Arcana method coerces its arguments, so anything on this
  # module that takes structured data reaches for it. File-wide rather than
  # per-describe: #complete grew a `details` hash and started needing it too.
  before do
    allow(casting_stub).to receive(:transmute) { |val, type|
      case type
      when :Hash    then val.is_a?(Hash) ? val : {}
      when :Boolean then ::ActiveModel::Type::Boolean.new.cast(val)
      when :Numeric then val.to_i
      else val
      end
    }
  end

  it "find('Vit') returns the matching chore" do
    expect(methods.find("Vit")).to eq(vitamins)
  end

  it "complete creates a completion and returns it" do
    expect { methods.complete("Vitamins") }.to change(ChoreCompletion, :count).by(1)
    completion = ChoreCompletion.order(:id).last
    expect(completion.chore_id).to eq(vitamins.id)
    expect(completion.user_id).to eq(user.id)
  end

  # The second argument is ChoreCompletionData now (timestamp + note), not a
  # bare timestamp string.
  it "complete with a timestamp records the supplied time" do
    when_at = Time.zone.local(2026, 4, 1, 7, 30, 0)
    methods.complete("Floss", { timestamp: when_at.iso8601 })
    completion = ChoreCompletion.order(:id).last
    expect(completion.completed_at.to_i).to eq(when_at.to_i)
  end

  it "complete carries a note onto the completion" do
    methods.complete("Floss", { note: "used the good floss" })
    expect(ChoreCompletion.order(:id).last.note).to eq("used the good floss")
  end

  it "uncomplete destroys today's most recent completion" do
    ChoreCompleter.new(vitamins, user).call
    expect { methods.uncomplete("Vitamins") }.to change(ChoreCompletion, :count).by(-1)
  end

  it "balance + today_earnings reflect completions" do
    ChoreCompleter.new(vitamins, user).call
    expect(methods.balance).to eq(1)
    expect(methods.today_earnings).to eq(1)
  end

  describe "#withdraw" do
    before { 5.times { ChoreCompleter.new(vitamins, user).call } }

    it "creates a withdrawal for a positive amount and nothing otherwise", :aggregate_failures do
      expect(methods.withdraw(0)).to be_nil
      expect(methods.withdraw(-1)).to be_nil

      record = methods.withdraw(3, "snack")
      expect(record).to be_a(ChoreWithdrawal)
      expect(record.amount_pebbles).to eq(3)
      expect(record.note).to eq("snack")
      expect(user.reload.chore_balance).to eq(2) # 5 earned - 3 withdrawn
    end
  end

  describe "#transfer" do
    let(:recipient) { create(:user) }
    before do
      share_chore_household!(user, recipient)
      20.times { ChoreCompleter.new(vitamins, user).call }
    end

    it "transfers to a household user by username or id, and to nobody else", :aggregate_failures do
      expect(methods.transfer(5, create(:user).username)).to be_nil
      expect(methods.transfer(5, "nobody-by-that-name")).to be_nil

      record = methods.transfer(7, recipient.username, "thx")
      expect(record).to be_a(ChoreTransfer)
      expect(record.to_user_id).to eq(recipient.id)
      expect(record.amount_pebbles).to eq(7)
      expect(user.reload.chore_balance).to eq(13)
      expect(recipient.reload.chore_balance).to eq(7)

      expect(methods.transfer(2, recipient.id)&.to_user_id).to eq(recipient.id)
    end
  end

  describe "#history" do
    let(:recipient) { create(:user) }
    before { share_chore_household!(user, recipient) }

    it "returns the user's completions + withdrawals + transfers, newest first" do
      # Earn enough for both the withdrawal and the transfer.
      5.times { ChoreCompleter.new(vitamins, user).call }
      create(:chore_withdrawal, user: user, amount_pebbles: 2, note: "w")
      create(:chore_transfer, from_user: user, to_user: recipient, amount_pebbles: 1, note: "t")
      rows = methods.history(nil, nil, :desc)
      kinds = rows.map { |r| r[:kind] }
      expect(kinds).to include("completion", "withdrawal", "transfer")
      transfer = rows.find { |r| r[:kind] == "transfer" }
      expect(transfer[:direction]).to eq("outgoing")
      expect(transfer[:counterparty_username]).to eq(recipient.username)
    end

    it "honours the limit and clamps it to 100" do
      30.times { create(:chore_withdrawal, user: user, amount_pebbles: 1) }
      expect(methods.history(nil, 10, :desc).size).to eq(10)
      expect(methods.history(nil, 10_000, :desc).size).to be <= 100
    end

    it "filters via tokenized query — `amount>N` works across all three feeds" do
      # Earn enough that the withdrawal + transfer validations clear.
      17.times { ChoreCompleter.new(vitamins, user).call }
      create(:chore_withdrawal, user: user, amount_pebbles: 1, note: "small")
      create(:chore_withdrawal, user: user, amount_pebbles: 9, note: "big")
      big_chore = create(:chore, created_by_user: user, name: "Big", reward_pebbles: 10)
      create(:chore_completion, chore: big_chore, user: user, paid_pebbles: 10, base_pebbles: 10)
      create(:chore_transfer, from_user: user, to_user: recipient, amount_pebbles: 7, note: "t")

      kept = methods.history("amount>5", nil, :desc)
      amounts = kept.map { |e| e[:amount_pebbles] || e[:paid_pebbles] }.compact.uniq.sort
      expect(amounts).to eq([7, 9, 10])
    end

    it "honours order :asc" do
      first = create(:chore_withdrawal, user: user, amount_pebbles: 1, created_at: 3.days.ago)
      last  = create(:chore_withdrawal, user: user, amount_pebbles: 2, created_at: 1.day.ago)
      asc = methods.history(nil, nil, :asc).map { |r| r[:id] }
      expect(asc.index(first.id)).to be < asc.index(last.id)
    end
  end

  describe "#complete_for" do
    let(:other) { create(:user, username: "Alchemibluum") }
    before { share_chore_household!(user, other) }

    it "credits the chosen user with the completion" do
      expect { methods.complete_for(vitamins, other.username) }.to change { other.chore_completions.count }.by(1)
      completion = ChoreCompletion.order(:id).last
      expect(completion.user_id).to eq(other.id)
      expect(completion.chore_id).to eq(vitamins.id)
    end

    it "uses the supplied timestamp" do
      when_at = Time.zone.local(2026, 4, 1, 7, 30, 0)
      methods.complete_for(vitamins, other.username, when_at.iso8601)
      completion = ChoreCompletion.order(:id).last
      expect(completion.completed_at.to_i).to eq(when_at.to_i)
    end

    it "returns nil for an unknown user" do
      expect(methods.complete_for(vitamins, "no-such-user")).to be_nil
    end

    it "returns nil for an unknown chore" do
      expect(methods.complete_for("nope", other.username)).to be_nil
    end

    it "resolves a chore by id" do
      methods.complete_for(vitamins.id, other.username)
      expect(ChoreCompletion.order(:id).last.chore_id).to eq(vitamins.id)
    end

    # The chore is looked up in the CREDITED user's scope, not the running
    # user's — otherwise "credit her for her chore" can never reach a chore
    # `visible_to_user` hides from everyone but her.
    it "reaches the credited user's personal chore, which the caller cannot see" do
      hers = create(
        :chore,
        created_by_user:     other,
        chore_household:     other.chore_household,
        name:                "Her Laundry",
        assigned_to_user_id: other.id,
        sharing_mode:        :personal,
      )
      expect(user.reload.accessible_chores).not_to include(hers)

      expect { methods.complete_for(hers.id, other.username) }.to(
        change { other.chore_completions.count }.by(1),
      )
      expect(ChoreCompletion.order(:id).last.chore_id).to eq(hers.id)
    end

    it "refuses a user outside the running user's household" do
      outsider = create(:user, username: "Outsider")
      create(:chore_household, owner_user: outsider)

      expect { methods.complete_for(vitamins, outsider.reload.username) }.not_to(
        change(ChoreCompletion, :count),
      )
      expect(methods.complete_for(vitamins, outsider.username)).to be_nil
    end

    it "refuses a user with no household at all" do
      loner = create(:user, username: "Loner")
      expect(methods.complete_for(vitamins, loner.username)).to be_nil
    end
  end

  describe "#add" do
    it "creates a chore from a minimal hash" do
      record = methods.add({ name: "Buy Milk" })
      expect(record).to be_a(Chore)
      expect(record.persisted?).to be true
      expect(record.name).to eq("Buy Milk")
      expect(record.created_by_user_id).to eq(user.id)
      expect(record.sharing_mode).to eq("personal")
    end

    it "returns nil and does not create when name is blank" do
      expect { methods.add({ name: "" }) }.not_to change(Chore, :count)
      expect(methods.add({ name: "  " })).to be_nil
    end

    it "honours sharing_mode :household" do
      record = methods.add({ name: "Trash", sharing_mode: "household", one_off: true })
      expect(record).to be_persisted
      expect(record.sharing_mode).to eq("household")
      expect(record.one_off).to be true
    end

    it "resolves assigned_to by username + leaves sharing_mode :personal" do
      other = create(:user, username: "Alchemibluum")
      record = methods.add({ name: "Vitamins", assigned_to: other.username })
      expect(record).to be_persisted
      expect(record.sharing_mode).to eq("personal")
      expect(record.assigned_to_user_id).to eq(other.id)
    end

    it "resolves assigned_to by id" do
      other = create(:user)
      record = methods.add({ name: "Vitamins", assigned_to: other.id })
      expect(record).to be_persisted
      expect(record.assigned_to_user_id).to eq(other.id)
    end

    it "sets starts_on from an iso8601 timestamp" do
      record = methods.add({ name: "Yardwork", starts_on: "2026-07-04T09:00:00-06:00" })
      expect(record.starts_on).to eq(Date.new(2026, 7, 4))
    end
  end

  describe "#update" do
    it "updates show_on_today_view from a ChoreData hash, both ways" do
      record = methods.update("Vitamins", { show_on_today_view: "always" })
      expect(record.id).to eq(vitamins.id)
      expect(record.show_on_today_view).to eq("always")

      methods.update("Vitamins", { show_on_today_view: "never" })
      expect(vitamins.reload.show_on_today_view).to eq("never")
    end

    it "drops an unknown show_on_today_view value rather than raising" do
      record = methods.update("Vitamins", { show_on_today_view: "bogus" })
      expect(record.show_on_today_view).to eq(vitamins.show_on_today_view)
    end

    it "legacy ChoreData.show_on_daily_view emits the new attribute key" do
      # Backward-compat for prod spells pre-rename. `ChoreData.show_on_daily_view(...)`
      # in Arcana code dispatches to the alias and must return a hash keyed by the new
      # `show_on_today_view` attr so the chore update path picks it up.
      expect(methods.show_on_daily_view("always")).to eq({ show_on_today_view: "always" })
    end

    it "updates name + starts_on together" do
      record = methods.update("Vitamins", { name: "Multivitamins", starts_on: "2026-07-04" })
      expect(record.name).to eq("Multivitamins")
      expect(record.starts_on).to eq(Date.new(2026, 7, 4))
    end

    it "returns the chore unchanged for an empty attrs hash" do
      record = methods.update("Vitamins", {})
      expect(record.id).to eq(vitamins.id)
      expect(vitamins.reload.name).to eq("Vitamins")
    end

    it "returns nil for an unknown chore" do
      expect(methods.update("nope-no-chore", { show_on_today_view: "always" })).to be_nil
    end
  end

  describe "priority" do
    it "bumps a chore until it's next done, and reads what it ranks at", :aggregate_failures do
      expect(methods.bump_priority("Vitamins", "high")).to eq(vitamins)
      expect(methods.current_priority("Vitamins")).to eq("high")

      ChoreCompleter.new(vitamins, user).call
      expect(methods.current_priority("Vitamins")).to eq("normal")
    end

    it "refuses a level that isn't one, leaving the chore alone", :aggregate_failures do
      expect(methods.bump_priority("Vitamins", "asap")).to be_nil
      expect(vitamins.reload.priority_bump).to be_nil
    end

    it "carries the priority rules on a ChoreData update", :aggregate_failures do
      methods.update(
        "Floss",
        {
          priority:                 "low",
          priority_bump:            "critical",
          escalate_after_days:      3,
          escalate_to:              "high",
          skip_if_done_within_days: 2,
        },
      )

      expect(floss.reload).to have_attributes(
        priority:                 "low",
        priority_bump:            "critical",
        escalate_after_days:      3,
        escalate_to:              "high",
        skip_if_done_within_days: 2,
      )
      expect(floss.priority_bumped_at).to be_present
    end

    it "drops a level that isn't one rather than saving the default" do
      methods.update("Floss", { priority: "urgent", escalate_to: "soon" })

      expect(floss.reload).to have_attributes(priority: "normal", escalate_to: nil)
    end
  end

  describe "cast from Arcana code" do
    let(:user) { User.me }
    let!(:chore) {
      Chore.create!(
        name:               "Wordle",
        created_by_user_id: user.id,
        reward_pebbles:     5,
      )
    }

    describe "#sync_event without a query (unconditional)" do
      let(:code) {
        <<~ARCANA
          event = Universal.input_data()::ActionEvent
          result = Chore.sync_event("Wordle", event)::Boolean
        ARCANA
      }

      def invoke_event(event, action)
        ::Arcana.cast(user, code, event.with_arcana_attrs(action: action))
      end

      it "creates a partner completion on :added, carrying the notes and mirroring edits" do
        at = Time.zone.local(2026, 5, 28, 14, 0, 0)
        event = user.action_events.create!(name: "Wordle", notes: "5/6 — guessed FERAL", timestamp: at)

        invoke_event(event, :added)

        completion = chore.chore_completions.find_by(user_id: user.id)
        expect(completion).to be_present
        expect(completion.completed_at).to be_within(1.second).of(at)
        expect(completion.metadata).not_to have_key("source")
        expect(completion.note).to eq("5/6 — guessed FERAL")

        event.update!(notes: "edited")
        invoke_event(event, :changed)
        expect(completion.reload.note).to eq("edited")
      end

      it "adopts an existing completion at the same time (no duplicate)" do
        at = Time.zone.local(2026, 5, 28, 14, 0, 0)
        pre = chore.chore_completions.create!(
          user: user, completed_at: at,
          day_key: ChoreDay.current(user, at: at)
        )
        event = user.action_events.create!(name: "Wordle", timestamp: at)

        invoke_event(event, :added)

        expect(chore.chore_completions.count).to eq(1)
        pre.reload
        expect(pre.metadata).not_to have_key("source")
      end

      it "moves the partner completion when timestamp changes (uses saved_changes old time)" do
        at = Time.zone.local(2026, 5, 28, 14, 0, 0)
        event = user.action_events.create!(name: "Wordle", timestamp: at)
        invoke_event(event, :added)

        new_at = Time.zone.local(2026, 5, 27, 12, 0, 0)
        event.update!(timestamp: new_at)
        ::Arcana.cast(
          user, code,
          event.with_arcana_attrs(action: :changed, changes: { "timestamp" => [at, new_at] })
        )

        completion = chore.chore_completions.find_by(user_id: user.id)
        expect(chore.chore_completions.count).to eq(1)
        expect(completion.completed_at).to be_within(1.second).of(new_at)
        expect(completion.day_key).to eq(ChoreDay.current(user, at: new_at))
      end

      it "destroys the linked completion on :removed" do
        event = user.action_events.create!(name: "Wordle", timestamp: Time.current)
        invoke_event(event, :added)
        expect(chore.chore_completions.count).to eq(1)

        invoke_event(event, :removed)
        expect(chore.chore_completions.count).to eq(0)
      end

      it "no-ops when called for a chore name that doesn't exist" do
        event = user.action_events.create!(name: "Wordle", timestamp: Time.current)
        ::Arcana.cast(
          user,
          "event = Universal.input_data()::ActionEvent\nresult = Chore.sync_event(\"Nope\", event)::Boolean",
          event.with_arcana_attrs(action: :added),
        )
        expect(ChoreCompletion.where(user_id: user.id).count).to eq(0)
      end
    end

    describe "#sync_event with event_attrs Hash (shared mapping shape)" do
      let!(:training_chore) {
        Chore.create!(name: "Whisper training", created_by_user_id: user.id, reward_pebbles: 3)
      }

      def call(chore_name, attrs_hash, event)
        attrs_lines = attrs_hash.each_with_index.map { |(k, v), i|
          "  kv#{i} = Hash.keyval(\"#{k}\", \"#{v}\")::Keyval"
        }.join("\n")
        code = <<~ARCANA
          event = Universal.input_data()::ActionEvent
          attrs = Hash.new({
          #{attrs_lines}
          })::Hash
          result = Chore.sync_event("#{chore_name}", event, attrs)::Boolean
        ARCANA
        ::Arcana.cast(user, code, event)
      end

      it "matches only when both name and notes match (AND), case-insensitively" do
        attrs = { name: "Whisper", notes: "Training" }
        [
          [{ name: "Whisper", notes: "Training" }, 1],
          [{ name: "whisper", notes: "training" }, 1],
          [{ name: "Whisper", notes: "Nap" }, 0],
          [{ name: "OtherThing", notes: "Training" }, 0],
        ].each { |event_attrs, created|
          ev = user.action_events.create!(**event_attrs, timestamp: Time.current)
          expect {
            call("Whisper training", attrs, ev.with_arcana_attrs(action: :added))
          }.to change { training_chore.chore_completions.count }.by(created), event_attrs.inspect
          training_chore.chore_completions.delete_all
        }
      end

      it "name-only attrs (no notes key) match any notes" do
        e1 = user.action_events.create!(name: "Whisper", notes: "Up", timestamp: Time.current)
        e2 = user.action_events.create!(name: "Whisper", notes: "Down", timestamp: 1.minute.ago)
        call("Whisper training", { name: "Whisper" }, e1.with_arcana_attrs(action: :added))
        call("Whisper training", { name: "Whisper" }, e2.with_arcana_attrs(action: :added))
        # Two events at distinct timestamps → one completion per event (no fingerprint adoption).
        expect(training_chore.chore_completions.count).to eq(2)
      end

      it "removes the partner completion when notes are edited to no longer match" do
        ev = user.action_events.create!(name: "Whisper", notes: "Training", timestamp: Time.current)
        call("Whisper training", { name: "Whisper", notes: "Training" }, ev.with_arcana_attrs(action: :added))
        expect(training_chore.chore_completions.count).to eq(1)

        ev.update!(notes: "Nap")
        call("Whisper training", { name: "Whisper", notes: "Training" }, ev.with_arcana_attrs(action: :changed, changes: { "notes" => ["Training", "Nap"] }))
        expect(training_chore.chore_completions.count).to eq(0)
      end

      it "still removes the linked completion on :removed regardless of attrs match" do
        ev = user.action_events.create!(name: "Whisper", notes: "Training", timestamp: Time.current)
        call("Whisper training", { name: "Whisper", notes: "Training" }, ev.with_arcana_attrs(action: :added))
        ev.update!(notes: "Nap")
        call("Whisper training", { name: "Whisper", notes: "Training" }, ev.with_arcana_attrs(action: :removed))
        expect(training_chore.chore_completions.count).to eq(0)
      end
    end

    describe "#sync_completion (Chore → Event direction)" do
      let!(:wordle) { Chore.create!(name: "Wordle", created_by_user_id: user.id, reward_pebbles: 5) }
      let!(:puppy_up) { Chore.create!(name: "Puppy Up", created_by_user_id: user.id, reward_pebbles: 1) }

      def call_sync(chore_name, completion, event_attrs_hash)
        attrs_lines = event_attrs_hash.each_with_index.map { |(k, v), i|
          "  kv#{i} = Hash.keyval(\"#{k}\", \"#{v}\")::Keyval"
        }.join("\n")
        code = <<~ARCANA
          completion = Universal.input_data()::Hash
          attrs = Hash.new({
          #{attrs_lines}
          })::Hash
          result = Chore.sync_completion("#{chore_name}", completion, attrs)::Boolean
        ARCANA
        ::Arcana.cast(user, code, completion)
      end

      context ":completed action" do
        it "creates a partner event with the desired attrs (and no source fingerprint on data)" do
          at = Time.zone.local(2026, 5, 28, 14, 0, 0)
          comp = wordle.chore_completions.create!(
            user: user, completed_at: at, day_key: ChoreDay.current(user, at: at),
          )
          comp.with_arcana_attrs(action: :completed)

          call_sync("Wordle", comp, name: "Wordle")

          event = user.action_events.find_by(name: "Wordle")
          expect(event).to be_present
          expect(event.timestamp).to be_within(1.second).of(comp.completed_at)
          expect(event.data || {}).not_to have_key("source")
        end

        it "creates with notes when event_attrs includes notes" do
          comp = puppy_up.chore_completions.create!(
            user: user, completed_at: Time.current, day_key: ChoreDay.current(user),
          )
          comp.with_arcana_attrs(action: :completed)

          call_sync("Puppy Up", comp, name: "Whisper", notes: "Up")

          event = user.action_events.find_by(name: "Whisper")
          expect(event.notes).to eq("Up")
          expect(event.data || {}).not_to have_key("source")
        end

        it "does NOT double-create when a matching event already exists at the same time" do
          at = Time.current
          # Pre-existing manually created event at the exact same time.
          pre = user.action_events.create!(name: "Wordle", notes: "4", timestamp: at)

          comp = wordle.chore_completions.create!(
            user: user, completed_at: at, day_key: ChoreDay.current(user, at: at),
          )
          comp.with_arcana_attrs(action: :completed)

          call_sync("Wordle", comp, name: "Wordle")

          events = user.action_events.where(name: "Wordle")
          expect(events.count).to eq(1)
          expect(events.first.id).to eq(pre.id)
          # mapping had no `notes:` so the manual note should be preserved
          expect(pre.reload.notes).to eq("4")
        end
      end

      context ":edited action — idempotent upsert" do
        let(:at) { Time.zone.local(2026, 5, 28, 14, 0, 0) }
        let(:comp) {
          wordle.chore_completions.create!(
            user: user, completed_at: at, day_key: ChoreDay.current(user, at: at),
          )
        }
        let!(:partner_event) {
          user.action_events.create!(name: "Wordle", timestamp: at)
        }

        it "no-ops (no DB write) when event already matches desired state" do
          comp.with_arcana_attrs(action: :edited)
          expect_any_instance_of(ActionEvent).not_to receive(:update!)
          result = call_sync("Wordle", comp, name: "Wordle")
          expect(result.ctx.dig(:vars, :result, :value)).to be(false)
        end

        it "uses saved_changes[:completed_at] to locate the partner, then moves it" do
          new_at = at + 1.hour
          comp.update!(completed_at: new_at, day_key: ChoreDay.current(user, at: new_at))
          comp.with_arcana_attrs(action: :edited, changes: { "completed_at" => [at, new_at] })

          call_sync("Wordle", comp, name: "Wordle")
          partner_event.reload
          expect(partner_event.timestamp).to be_within(1.second).of(new_at)
          expect(user.action_events.count).to eq(1)
        end

        it "creates an event if none exists at the prev or current time" do
          orphan_comp = wordle.chore_completions.create!(
            user: user, completed_at: Time.zone.local(2026, 5, 25, 9, 0, 0),
            day_key: ChoreDay.current(user, at: Time.zone.local(2026, 5, 25, 9, 0, 0))
          )
          orphan_comp.with_arcana_attrs(action: :edited)
          call_sync("Wordle", orphan_comp, name: "Wordle")

          events = user.action_events.where(name: "Wordle", timestamp: orphan_comp.completed_at)
          expect(events.count).to eq(1)
          expect(events.first.data || {}).not_to have_key("source")
        end
      end

      context ":uncompleted action" do
        it "destroys the partner event at the completion's completed_at" do
          at = Time.current
          comp_id = wordle.chore_completions.create!(
            user: user, completed_at: at, day_key: ChoreDay.current(user, at: at),
          ).id
          user.action_events.create!(name: "Wordle", timestamp: at)

          fake_destroyed = { id: comp_id, action: :uncompleted, completed_at: at, metadata: {}, chore_name: "Wordle" }
          call_sync("Wordle", fake_destroyed, name: "Wordle")

          expect(user.action_events.where(name: "Wordle").count).to eq(0)
        end

        it "no-ops when there's no partner event" do
          fake_destroyed = { id: 999_999, action: :uncompleted, completed_at: Time.current, metadata: {}, chore_name: "Wordle" }
          expect { call_sync("Wordle", fake_destroyed, name: "Wordle") }.not_to raise_error
        end
      end

      context "chore_name dispatch filter" do
        it "no-ops when the chore_name arg doesn't match the completion's chore" do
          comp = wordle.chore_completions.create!(
            user: user, completed_at: Time.current, day_key: ChoreDay.current(user),
          )
          comp.with_arcana_attrs(action: :completed)

          # Pass the WRONG chore name — should be silently ignored
          call_sync("Puppy Up", comp, name: "Whisper", notes: "Up")

          expect(user.action_events.count).to eq(0)
        end
      end
    end

    describe "ActionEvent#matches? (general-purpose Arcana matcher)" do
      let(:code) {
        <<~ARCANA
          event = Universal.input_data()::ActionEvent
          result = event.matches?("name::Whisper notes::Up")::Boolean
        ARCANA
      }

      it "matches by the query, and a blank query matches anything" do
        up = user.action_events.create!(name: "Whisper", notes: "Up", timestamp: Time.current)
        down = user.action_events.create!(name: "Whisper", notes: "Down", timestamp: Time.current)
        expect(::Arcana.cast(user, code, up).ctx.dig(:vars, :result, :value)).to be(true)
        expect(::Arcana.cast(user, code, down).ctx.dig(:vars, :result, :value)).to be(false)

        blank = "event = Universal.input_data()::ActionEvent\nresult = event.matches?(\"\")::Boolean"
        expect(::Arcana.cast(user, blank, down).ctx.dig(:vars, :result, :value)).to be(true)
      end
    end

    describe "Chore.add with ChoreData.marked_due_at" do
      it "stamps marked_due_at at the chore-day start for a Date arg" do
        target_ts = (ChoreDay.starts_at(ChoreDay.current(user), user) + 2.days) + 8.hours
        code = <<~'ARCANA'
          ts = Universal.input_data()::Date
          created = Chore.add({
            c0 = ChoreData.name("Single Vacuum")::Hash
            c1 = ChoreData.one_off(true)::Hash
            c2 = ChoreData.marked_due_at(ts)::Hash
          })::Chore
        ARCANA
        ::Arcana.cast(user, code, target_ts)
        added = user.accessible_chores.find_by(name: "Single Vacuum")
        expect(added).to be_present
        expect(added.marked_due_at).to eq(ChoreDay.starts_at(target_ts.to_date, user))
      end

      it "anchors an invocation-timestamp datetime to that day's chore-day start" do
        now = Time.zone.local(2026, 6, 9, 14, 30, 0)
        travel_to(now) do
          code = <<~'ARCANA'
            ts = Universal.input_data()::Date
            created = Chore.add({
              c0 = ChoreData.name("Timestamp Chore")::Hash
              c1 = ChoreData.one_off(true)::Hash
              c2 = ChoreData.marked_due_at(ts)::Hash
            })::Chore
          ARCANA
          ::Arcana.cast(user, code, now)
          added = user.accessible_chores.find_by(name: "Timestamp Chore")
          expect(added.marked_due_at).to eq(ChoreDay.starts_at(ChoreDay.current(user, at: now), user))
        end
      end
    end

    describe "#mark_due / #unmark_due" do
      it "stamps marked_due_at on the matched chore, clears it, and tolerates no match" do
        mark = -> { chore.reload.marked_due_at }
        expect { ::Arcana.cast(user, 'result = Chore.mark_due("Wordle")::Chore') }.to change(mark, :call).from(nil)
        expect(chore.marked_due_at).to be_within(2.seconds).of(Time.current)

        expect { ::Arcana.cast(user, 'result = Chore.unmark_due("Wordle")::Chore') }.to change(mark, :call).to(nil)

        expect { ::Arcana.cast(user, 'result = Chore.mark_due("Nonexistent")::Chore') }.not_to raise_error
      end
    end

    describe "#done_today" do
      def done_today(name)
        ::Arcana.cast(user,
          <<~ARCANA,
            done = Chore.done_today("#{name}")::Boolean
            out = Universal.return(done)::Boolean
          ARCANA
        ).result
      end

      it "is true only for a completion on today's chore-day" do
        expect(done_today("Wordle")).to be(false)
        expect(done_today("Nonexistent")).to be(false)

        ChoreCompleter.new(chore, user, at: 2.days.ago).call
        expect(done_today("Wordle")).to be(false)

        ChoreCompleter.new(chore, user, at: Time.current).call
        expect(done_today("Wordle")).to be(true)
      end
    end

    describe "#ask_who_did_it" do
      def ask(name, at)
        ::Arcana.cast(user,
          <<~ARCANA,
            *input = Universal.input_data()::Hash
            at = input.get("at")::Date
            asked = Chore.ask_who_did_it("#{name}", at)::Summons
          ARCANA
          { "at" => at },
        )
      end

      it "marks the chore done by a stand-in and asks who did it at that time" do
        at = 20.minutes.ago.change(usec: 0)
        expect { ask("Wordle", at) }.to change { user.summonses.count }.by(1)

        summons = user.summonses.order(:id).last
        stand_in = ChoreCompletion.find(summons.params["completion_id"])
        expect(summons.params["source"]).to eq(ChoreWhoDidIt::SOURCE)
        expect(summons.params["chore_id"]).to eq(chore.id)
        expect(stand_in).to have_attributes(chore_id: chore.id, anonymous: true, skipped_reason: ChoreWhoDidIt::WAITING)
        expect(stand_in.completed_at).to be_within(1.second).of(at)
      end

      it "asks about now without a time, and nothing without a chore" do
        ask("Wordle", nil)
        stand_in = ChoreCompletion.where(chore: chore).order(:id).last
        expect(stand_in.completed_at).to be_within(5.seconds).of(Time.current)

        expect { ask("Nonexistent", nil) }.not_to change { user.summonses.count }
      end
    end

    describe "#complete" do
      it "name-only and empty-block forms complete with no note" do
        ['c = Chore.complete("Wordle")::Any', 'c = Chore.complete("Wordle", {})::Any'].each { |code|
          completions = -> { user.chore_completions.count }
          expect { ::Arcana.cast(user, code) }.to change(completions, :call).by(1), code
          expect(user.chore_completions.order(:id).last.note).to be_blank
        }
      end

      it "persists the note set via ChoreCompletionData content block" do
        code = <<~'ARCANA'
          c = Chore.complete("Wordle", {
            n = ChoreCompletionData.note("from spec")::Hash
          })::Any
        ARCANA
        expect { ::Arcana.cast(user, code) }.to change { user.chore_completions.count }.by(1)
        expect(user.chore_completions.order(:id).last.note).to eq("from spec")
      end

      it "uses ChoreCompletionData.timestamp inside the content block" do
        ts = Time.zone.local(2026, 6, 9, 12, 30, 0)
        code = <<~'ARCANA'
          *input = Universal.input_data()::Hash
          ts = input.get("ts")::Date
          c = Chore.complete("Wordle", {
            t = ChoreCompletionData.timestamp(ts)::Hash
          })::Any
        ARCANA
        ::Arcana.cast(user, code, { "ts" => ts })
        completion = user.chore_completions.order(:id).last
        expect(completion.completed_at).to be_within(1.second).of(ts)
      end

      it "drops the Date.transmute(nil) epoch in ChoreCompletionData.timestamp" do
        now = Time.zone.local(2026, 6, 10, 9, 0, 0)
        code = <<~'ARCANA'
          *input = Universal.input_data()::Hash
          ts = input.get("timestamp")::Date
          c = Chore.complete("Wordle", {
            t = ChoreCompletionData.timestamp(ts)::Hash
          })::Any
        ARCANA
        Timecop.freeze(now) {
          ::Arcana.cast(user, code, {})
        }
        completion = user.chore_completions.order(:id).last
        expect(completion.completed_at).to be_within(1.second).of(now)
        expect(completion.completed_at.year).to eq(2026)
      end
    end

    describe "ChoreData.notes" do
      it "writes the notes on Chore.add and replaces them on Chore.update" do
        code = <<~'ARCANA'
          created = Chore.add({
            c0 = ChoreData.name("Read the contract")::Hash
            c1 = ChoreData.notes("https://ardesian.com/emails/42")::Hash
          })::Chore
          updated = Chore.update("Wordle", {
            u0 = ChoreData.notes("new words")::Hash
          })::Chore
        ARCANA
        ::Arcana.cast(user, code)

        expect(user.accessible_chores.find_by(name: "Read the contract").notes).to eq("https://ardesian.com/emails/42")
        expect(chore.reload.notes).to eq("new words")
      end
    end

    describe "reading a found chore" do
      it "gives its id and full name, and blank when nothing matched" do
        code = <<~'ARCANA'
          found = Chore.find("Word")::Chore
          foundId = found.id()::Numeric
          foundName = found.name()::String
          missing = Chore.find("Nothing called this")::Chore
          missingName = missing.name()::String
        ARCANA
        Arcana::Validator.validate!(code)
        vars = ::Arcana.cast(user, code).ctx[:vars]

        expect(vars.dig(:foundId, :value)).to eq(chore.id)
        expect(vars.dig(:foundName, :value)).to eq("Wordle")
        expect(vars.dig(:missingName, :value)).to eq("")
      end
    end
  end
end
