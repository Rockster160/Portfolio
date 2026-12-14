require "rails_helper"

RSpec.describe Dispel do
  let(:user) { create(:user) }

  def did(label, source: :words, &)
    Interaction.open(user, source: source, label: label, &)
  end

  def log!(name)
    did("log #{name}") { ActionEvent.create!(user: user, name: name, timestamp: Time.current, data: {}) }
  end

  describe ".call" do
    it "takes away what the newest direct interaction made and names it" do
      event = log!("Shower")

      expect(described_class.call(user)).to eq("Reverted log Shower")
      expect(ActionEvent.exists?(event.id)).to be(false)
    end

    it "reads a row as untouched whatever zone the dispel runs in" do
      event = log!("Shower")

      expect(Time.use_zone("Hawaii") { described_class.call(user) }).to eq("Reverted log Shower")
      expect(ActionEvent.exists?(event.id)).to be(false)
    end

    it "says so when there is nothing to dispel" do
      expect(described_class.call(user)).to eq("Nothing to dispel")
      expect(described_class.call(user, "fan")).to eq(%(Nothing matching "fan" to dispel))
    end

    it "never picks something the background did on its own" do
      Interaction.open(user, source: :prophecy) {
        ActionEvent.create!(user: user, name: "Nightly", timestamp: Time.current, data: {})
      }

      expect(described_class.call(user)).to eq("Nothing to dispel")
      expect(ActionEvent.where(name: "Nightly")).to exist
    end

    it "skips an interaction that changed nothing" do
      shower = log!("Shower")
      did("what's the weather") { Interaction.current.persist! }

      expect(described_class.call(user)).to eq("Reverted log Shower")
      expect(ActionEvent.exists?(shower.id)).to be(false)
    end

    it "moves on to the one before once the newest is dispelled" do
      coffee = log!("Coffee")
      shower = log!("Shower")

      described_class.call(user)
      described_class.call(user)

      expect(ActionEvent.where(id: [coffee.id, shower.id])).to be_empty
    end

    it "keeps something touched since and says so", :aggregate_failures do
      event = log!("Shower")
      event.update!(notes: "cold")

      expect(described_class.call(user)).to eq("Couldn't revert log Shower. Kept the Shower log, changed since")
      expect(event.reload).to be_persisted
    end

    it "puts back the old columns of an edit" do
      event = ActionEvent.create!(user: user, name: "Coffee", timestamp: Time.current, data: {})
      did("rename coffee") { event.update!(name: "Latte") }

      described_class.call(user)

      expect(event.reload.name).to eq("Coffee")
    end

    it "brings a deleted row back with its own id" do
      event = ActionEvent.create!(user: user, name: "Coffee", notes: "oat", timestamp: Time.current, data: {})
      did("delete coffee") { event.destroy! }

      described_class.call(user)

      expect(ActionEvent.find(event.id).notes).to eq("oat")
    end

    it "walks back everything the action set off, not just its first write" do
      list = create(:list, user: user)
      event = nil
      did("log Shower") {
        event = ActionEvent.create!(user: user, name: "Shower", timestamp: Time.current, data: {})
        list.list_items.add("Towel")
      }

      described_class.call(user)

      expect(ActionEvent.exists?(event.id)).to be(false)
      expect(list.list_items.reload.map(&:name)).to be_empty
    end

    it "says an answered check-in was kept" do
      summons = did("ask about sleep") { Summons.create!(user: user, question: "How did you sleep?") }
      summons.update!(response: { "answer" => "fine" })

      expect(described_class.call(user)).to include("Kept the How did you sleep? check-in, answered since")
    end

    it "releases a vow that hasn't fired and keeps one that has", :aggregate_failures do
      pending_one = fired_one = nil
      did("plan the evening") {
        pending_one = Vow.create!(user: user, invoke: :later, execute_at: 1.day.from_now, data: {})
        fired_one = Vow.create!(user: user, invoke: :soon, name: "Kettle", execute_at: 1.minute.ago, data: {})
      }
      fired_one.started!

      reply = described_class.call(user)

      expect(Vow.exists?(pending_one.id)).to be(false)
      expect(Vow.exists?(fired_one.id)).to be(true)
      expect(reply).to include("Kept the Kettle, it already went off")
    end

    it "says what can't be taken back" do
      did("print the label") { Dispel::Devices.one_way(:printer, "the print") }

      expect(described_class.call(user)).to eq("Reverted print the label. The print can't be taken back")
    end

    it "keeps the Arcana bus quiet while putting things back" do
      event = log!("Shower")
      fired = []
      allow(Arcana::Casting).to receive(:run_invocation) { |_user, scope, *| fired << scope.to_sym }

      described_class.call(user)

      expect(fired).not_to include(:event)
      expect(ActionEvent.exists?(event.id)).to be(false)
    end

    it "keeps the bus quiet when the dispel commits after the walk has finished" do
      agenda = create(:agenda, user: user)
      did("add dentist") {
        agenda.agenda_items.create!(name: "Dentist", kind: :event, start_at: 1.day.from_now, end_at: 1.day.from_now + 1.hour)
      }
      fired = []
      allow(Arcana::Casting).to receive(:run_invocation) { |_user, scope, *| fired << scope.to_sym }

      ActiveRecord::Base.transaction { described_class.call(user) }

      expect(AgendaItem.find_by(name: "Dentist")).to be_cancelled
      expect(fired - Dispel::VIEW_SCOPES).to be_empty
    end

    it "never dispels the words that asked for it" do
      shower = log!("Shower")
      reply = did("undo") {
        ActionEvent.create!(user: user, name: "Said undo", timestamp: Time.current, data: {})
        described_class.call(user)
      }

      expect(reply).to eq("Reverted log Shower")
      expect(ActionEvent.exists?(shower.id)).to be(false)
    end

    describe "with words" do
      it "picks the newest one whose label matches" do
        shower = log!("Shower")
        coffee = log!("Coffee")

        expect(described_class.call(user, "the shower")).to eq("Reverted log Shower")
        expect(ActionEvent.exists?(shower.id)).to be(false)
        expect(ActionEvent.exists?(coffee.id)).to be(true)
      end

      it "picks one named for the words over a newer one that only touched something by that name" do
        pressed = did("Whisper Quiet Btn") {
          ActionEvent.create!(user: user, name: "Nap", timestamp: Time.current, data: {})
        }
        answered = did("answer Set Whisper to Home?") {
          ActionEvent.create!(user: user, name: "Quiet", timestamp: Time.current, data: {})
        }

        expect(described_class.call(user, "quiet")).to eq("Reverted Whisper Quiet Btn")
        expect(ActionEvent.exists?(pressed.id)).to be(false)
        expect(ActionEvent.exists?(answered.id)).to be(true)
      end

      it "matches on what was touched when the label doesn't say" do
        list = create(:list, user: user)
        event = did("hmm") { ActionEvent.create!(user: user, name: "Shower", timestamp: Time.current, data: {}) }
        did("hmm again") { list.list_items.add("Towel") }

        described_class.call(user, "event")

        expect(ActionEvent.exists?(event.id)).to be(false)
        expect(list.list_items.reload.map(&:name)).to eq(["Towel"])
      end
    end
  end

  describe "rows hung off it since" do
    def game_on!(event)
      GamePlay.create!(
        user:         user,
        name:         "Catan",
        client_uuid:  SecureRandom.uuid,
        action_event: event,
      )
    end

    it "refuses the whole dispel, names what is in the way, and takes nothing", :aggregate_failures do
      event = log!("Game night")
      game = game_on!(event)

      reply = described_class.call(user)

      expect(reply).to eq(
        "Couldn't revert log Game night: the Game night log has a game play added since. " \
        "Dispel or delete it first",
      )
      expect(ActionEvent.exists?(event.id)).to be(true)
      expect(game.reload.action_event_id).to eq(event.id)
      expect(Interaction.where(user: user, source: :dispel)).to be_empty

      game.destroy!
      expect(described_class.call(user)).to eq("Reverted log Game night")
    end

    it "refuses a recast that would delete it again" do
      event = log!("Game night")
      did("delete Game night") { event.destroy! }
      described_class.call(user)
      game_on!(ActionEvent.find(event.id))

      expect(described_class.recast(user)).to start_with("Couldn't recast delete Game night")
      expect(ActionEvent.exists?(event.id)).to be(true)
    end

    it "takes a repeating series with the dates its rule drew since", :aggregate_failures do
      allow(AgendaTravelChainSyncWorker).to receive(:perform_async)
      agenda = create(:agenda, user: user)
      schedule = did("add dinner") {
        AgendaSchedule.create!(
          agenda: agenda, name: "Dinner", kind: :event, duration_minutes: 60,
          starts_on: user.timezone { Date.current }, start_time: "23:59",
          recurrence: { "freq" => "daily" }
        )
      }
      drawn = schedule.agenda_items.count
      schedule.materialize_upcoming!(through: 5.days.from_now)
      expect(schedule.agenda_items.count).to be > drawn

      expect(described_class.call(user)).to eq("Reverted add dinner")
      expect(AgendaItem.where(agenda_schedule_id: schedule.id)).to be_empty
    end
  end

  describe ".recast" do
    it "puts back what the dispel took away, with the same id" do
      event = log!("Shower")
      described_class.call(user)

      expect(described_class.recast(user)).to eq("Recast log Shower")
      expect(ActionEvent.find(event.id).name).to eq("Shower")
    end

    it "lets a plain dispel find the original again afterwards" do
      event = log!("Shower")
      described_class.call(user)
      described_class.recast(user)

      expect(described_class.call(user)).to eq("Reverted log Shower")
      expect(ActionEvent.exists?(event.id)).to be(false)
    end

    it "brings a repeating series back with its own dates, not a second set", :aggregate_failures do
      allow(AgendaTravelChainSyncWorker).to receive(:perform_async)
      agenda = create(:agenda, user: user)
      schedule = did("add dinner") {
        AgendaSchedule.create!(
          agenda: agenda, name: "Dinner", kind: :event, duration_minutes: 60,
          starts_on: user.timezone { Date.current }, start_time: "23:59",
          recurrence: { "freq" => "daily" }
        )
      }
      dates = schedule.agenda_items.pluck(:id)
      expect(dates).to be_present

      described_class.call(user)
      expect(AgendaSchedule.exists?(schedule.id)).to be(false)

      described_class.recast(user)
      expect(schedule.reload.agenda_items.pluck(:id)).to match_array(dates)
    end

    it "doesn't treat a second recast as a dispel" do
      event = log!("Shower")
      described_class.call(user)
      described_class.recast(user)

      expect(described_class.recast(user)).to eq("Nothing to recast")
      expect(ActionEvent.exists?(event.id)).to be(true)
    end

    it "is not what a second dispel does" do
      coffee = log!("Coffee")
      shower = log!("Shower")
      described_class.call(user)
      described_class.call(user)

      expect(ActionEvent.where(id: [coffee.id, shower.id])).to be_empty
    end
  end

  describe "Familiar" do
    let(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar") }
    let(:ctx) { Familiar::TalentContext.new(user, conversation: convo) }

    it "names a talent call by its verb and what it did" do
      Familiar::Talents.dispatch(Familiar::Talents[:log_event], { name: "Shower" }, ctx)

      expect(Interaction.last).to have_attributes(source: "familiar", kind: "direct", label: "log Shower")
    end

    it "dispels through the talent, confirming what it found first", :aggregate_failures do
      Familiar::Talents.dispatch(Familiar::Talents[:log_event], { name: "Shower" }, ctx)
      talent = Familiar::Talents[:dispel]

      confirm = talent[:confirm].call({}, ctx)
      result = talent[:execute].call(confirm[:resolved], ctx)

      expect(confirm[:summary]).to eq("Dispel log Shower?")
      expect(result[:summary]).to eq("Reverted log Shower")
      expect(ActionEvent.where(name: "Shower")).to be_empty
    end

    it "only reaches back a little without words" do
      Familiar::Talents.dispatch(Familiar::Talents[:log_event], { name: "Shower" }, ctx)
      Interaction.update_all(created_at: 5.hours.ago)

      expect { Familiar::Talents[:dispel][:confirm].call({}, ctx) }.to raise_error(/nothing recent to dispel/)
      expect(Familiar::Talents[:dispel][:confirm].call({ matching: "shower" }, ctx)[:summary]).to eq("Dispel log Shower?")
    end

    it "recasts through the talent" do
      Familiar::Talents.dispatch(Familiar::Talents[:log_event], { name: "Shower" }, ctx)
      described_class.call(user)

      expect(Familiar::Talents[:recast][:execute].call({}, ctx)[:summary]).to eq("Recast log Shower")
      expect(ActionEvent.where(name: "Shower")).to exist
    end

    it "puts back a model that isn't dispellable yet through its descriptor, and recasts it" do
      user.update!(chore_household: ChoreHousehold.create!(name: "Home", owner_user: user))
      talent = Familiar::Talents[:define_term]
      payload = { term: "dealeo", meaning: "deal" }
      Familiar::Talents.dispatch(talent, payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
      expect(HouseholdGlossaryTerm.where(term: "dealeo")).to exist

      described_class.call(user)
      expect(HouseholdGlossaryTerm.where(term: "dealeo")).to be_empty

      described_class.recast(user)
      expect(HouseholdGlossaryTerm.where(term: "dealeo")).to exist
    end

    it "flips the activity and its checklist row when dispelled another way", :aggregate_failures do
      outcome = Familiar::Talents.dispatch(Familiar::Talents[:log_event], { name: "Shower" }, ctx)
      action = ConversationAction.create!(
        user: user, conversation: convo, kind: :custom, talent_name: "familiar_proposals",
        multi_select: true, talent_input: {},
        buttons: [{
          "id"           => 1,
          "talent_name"  => "log_event",
          "status"       => "executed",
          "dispellable"  => true,
          "activity_ids" => [outcome[:activity_id]],
          "result"       => outcome[:data].deep_stringify_keys,
        }]
      )

      described_class.call(user)

      expect(FamiliarActivity.find(outcome[:activity_id]).dispelled_at).to be_present
      expect(action.reload.buttons.first["status"]).to eq("dispelled")
    end

    it "unticking the row walks back the interaction" do
      outcome = Familiar::Talents.dispatch(Familiar::Talents[:log_event], { name: "Shower" }, ctx)
      action = ConversationAction.create!(
        user: user, conversation: convo, kind: :custom, talent_name: "familiar_proposals",
        multi_select: true, talent_input: {},
        buttons: [{
          "id"           => 1,
          "talent_name"  => "log_event",
          "status"       => "executed",
          "dispellable"  => true,
          "activity_ids" => [outcome[:activity_id]],
          "result"       => outcome[:data].deep_stringify_keys,
        }]
      )

      Familiar::ProposalExecutor.dispel!(action.id, 1)

      expect(ActionEvent.where(name: "Shower")).to be_empty
      expect(described_class.call(user)).to eq("Nothing to dispel")
    end

    it "keeps a row ticked, saying why, while something hangs off it", :aggregate_failures do
      outcome = Familiar::Talents.dispatch(Familiar::Talents[:log_event], { name: "Game night" }, ctx)
      action = ConversationAction.create!(
        user: user, conversation: convo, kind: :custom, talent_name: "familiar_proposals",
        multi_select: true, talent_input: {},
        buttons: [{
          "id"           => 1,
          "talent_name"  => "log_event",
          "status"       => "executed",
          "dispellable"  => true,
          "activity_ids" => [outcome[:activity_id]],
          "result"       => outcome[:data].deep_stringify_keys,
        }]
      )
      event = ActionEvent.find_by!(name: "Game night")
      game = GamePlay.create!(
        user:         user,
        name:         "Catan",
        client_uuid:  SecureRandom.uuid,
        action_event: event,
      )

      expect { Familiar::ProposalExecutor.dispel!(action.id, 1) }.to raise_error(Dispel::Blocked)
      row = action.reload.buttons.first
      expect(row["status"]).to eq("executed")
      expect(row["error_message"]).to include("has a game play added since")
      expect(ActionEvent.exists?(event.id)).to be(true)

      game.destroy!
      Familiar::ProposalExecutor.dispel!(action.id, 1)
      row = action.reload.buttons.first
      expect(row["status"]).to eq("dispelled")
      expect(row).not_to have_key("error_message")
    end
  end
end
