RSpec.describe Arcana::Runes::Chore do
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
      expect { ::Arcana.cast(user, code) }
        .to change { user.chore_completions.count }.by(1)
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
