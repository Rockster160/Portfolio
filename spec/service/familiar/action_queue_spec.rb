require "rails_helper"

# What Familiar asks for in one turn becomes ordered STEPS, and only the first thing
# that needs the person goes out with the reply. The rest rides on it and lands
# when they resolve it.
RSpec.describe "Familiar action queue" do
  let(:user)       { create(:user) }
  let(:partner)    { create(:user) }
  let(:her)        { partner.username } # first_name == username for factory users
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
  let!(:convo)     {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }
  let(:at) { Time.current.tomorrow.change(hour: 13) }

  before {
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(AgendaTravelChainSyncWorker).to receive(:perform_async)
    allow(Familiar::CompanionRelay).to receive(:deliver!)
    allow(::Arcana).to receive(:invoke).and_return(true)
    ChoreHouseholdMembership.create!(chore_household: household, user: partner, role: :member)
    user.update!(chore_household_id: household.id)
    partner.update!(chore_household_id: household.id)
    convo.update_columns(familiar_theme: "byte")
  }

  def summons_for(name)
    Summons.create!(user: user, answer_type: :single, question: "Who did: #{name}?", options: [
      { "type" => "text", "default" => "", "question" => "Who did it?" },
    ])
  end

  def turn!(body, tool_calls, text: "Here you go.")
    inbound = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: body)
    client  = FakeFamiliarClient.new([{ tool_calls: tool_calls }, { text: text }])
    Familiar::Oracle::Turn.run!(inbound, client: client)
    client
  end

  # The output the model was handed for one call, as the talent reported it.
  def output_for(client, call_id)
    outputs = client.calls.last.input.select { |i| i[:type] == :function_call_output }
    JSON.parse(outputs.find { |o| o[:call_id] == call_id }[:output])
  end

  # A gate: something that waits for a tap. Any level-3 talent does — what's being
  # tested is the queue, not the event. Agenda and chore writes have both since
  # moved to level 2 and run on arrival, so an edit to a logged event is the
  # cheapest thing left that still waits on the person.
  def gate_call(id, title)
    ActionEvent.find_or_create_by!(user: user, name: title) { |e| e.timestamp = Time.current }
    { name: :edit_event, call_id: id, arguments: { "event" => title, "notes" => "from #{id}" } }
  end

  def tell_call(id, message)
    { name: :message_partner, call_id: id, arguments: { "to" => her, "message" => message } }
  end

  def answer_call(id, summons)
    { name: :answer_summons, call_id: id, arguments: { "id" => summons.id, "answers" => { "Who did it?" => user.username } } }
  end

  def wait_call(id, seconds)
    { name: :set_timer, call_id: id, arguments: { "seconds" => seconds, "then_continue" => true } }
  end

  def timer_call(id, seconds)
    { name: :set_timer, call_id: id, arguments: { "seconds" => seconds } }
  end

  def timer_gates
    ConversationAction.where(conversation: convo, talent_name: Familiar::ProposalBuilder::TIMER_GATE).order(:id)
  end

  # Oldest first. Timer.ordered sorts by board position and then id DESCENDING,
  # which is the wrong end when a spec wants "the wait that was set first".
  def timers
    Timer.where(user_id: user.id, kind: :countdown).order(:id)
  end

  def forms
    ConversationAction.where(conversation: convo, talent_name: Familiar::FormAction::TALENT_NAME).order(:id)
  end

  def checklists
    ConversationAction.where(conversation: convo, talent_name: "familiar_proposals").order(:id)
  end

  def relays
    FamiliarRelay.where(from_user_id: user.id)
  end

  # ---- batching: things asked for together still arrive together -----------

  it "posts every summons at once when one message answers all of them" do
    summonses = ["Puppy Down", "Puppy Fed", "Puppy Up"].map { |n| summons_for(n) }

    turn!(
      "I did the down, Chelsea did the others",
      summonses.each_with_index.map { |p, i| answer_call("c#{i}", p) },
    )

    expect(forms.count).to eq(3)
    expect(forms.map { |a| a.message.body }).to eq(summonses.map(&:question))
    # All three are live right now — none is waiting on another.
    expect(forms.map(&:state).uniq).to eq(["pending"])
  end

  it "keeps two of them on one checklist rather than making them a chain" do
    turn!("add shower and laundry", [gate_call("c1", "Shower"), gate_call("c2", "Laundry")])

    expect(checklists.count).to eq(1)
    expect(checklists.first.buttons.pluck("label")).to eq(["Shower", "Laundry"])
  end

  # ---- chaining: one thing at a time, in the order it was asked for --------

  it "holds a checklist behind a form until the form is sent, and tells the model it is queued" do
    summons = summons_for("Puppy Down")

    client = turn!(
      "answer the puppy summons then put laundry on my agenda",
      [answer_call("c1", summons), gate_call("c2", "Laundry")],
    )

    expect(forms.count).to eq(1)
    expect(checklists).to be_empty
    expect(output_for(client, "c2")["status"]).to eq("queued")

    Familiar::FormAction.submit!(forms.first, values: { "Who did it?" => user.username })

    expect(checklists.count).to eq(1)
    expect(checklists.first.buttons.pluck("label")).to eq(["Laundry"])
  end

  it "holds a form behind a checklist until the checkbox is tapped" do
    summons = summons_for("Puppy Down")

    turn!(
      "add laundry, then let's do that summons",
      [gate_call("c1", "Laundry"), answer_call("c2", summons)],
    )

    expect(forms).to be_empty
    expect(checklists.count).to eq(1)

    Familiar::ProposalExecutor.perform(checklists.first.id, [1])

    expect(forms.count).to eq(1)
    expect(forms.first.message.body).to eq(summons.question)
  end

  it "walks a three-step chain one gate at a time" do
    turn!("add shower, tell Chelsea, then add laundry", [
      gate_call("c1", "Shower"),
      tell_call("c2", "Shower's on the agenda."),
      gate_call("c3", "Laundry"),
    ])

    expect(checklists.count).to eq(1)
    expect(relays).to be_empty

    Familiar::ProposalExecutor.perform(checklists.first.id, [1])

    # The message goes out AND the next checklist appears, in that order.
    expect(relays.count).to eq(1)
    expect(checklists.count).to eq(2)
    expect(checklists.last.buttons.pluck("label")).to eq(["Laundry"])
  end

  it "carries the rest of the chain onto whatever it just posted" do
    summons = summons_for("Puppy Down")
    turn!("add shower, do the summons, then add laundry", [
      gate_call("c1", "Shower"),
      answer_call("c2", summons),
      gate_call("c3", "Laundry"),
    ])

    # Gate 1 is the Shower checklist; the form and the second checklist wait.
    expect(checklists.count).to eq(1)
    expect(forms).to be_empty

    Familiar::ProposalExecutor.perform(checklists.first.id, [1])

    # Gate 2 is the form, and it took the last step along with it.
    expect(forms.count).to eq(1)
    expect(checklists.count).to eq(1)
    expect(forms.first.talent_input["deferred"].pluck("kind")).to eq(["rows"])

    Familiar::FormAction.submit!(forms.first, values: { "Who did it?" => user.username })

    expect(checklists.count).to eq(2)
    expect(checklists.last.buttons.pluck("label")).to eq(["Laundry"])
    expect(checklists.last.talent_input["deferred"]).to be_blank
  end

  # ---- waiting: the gate is the clock, not the person ----------------------
  describe "a wait in the middle of a sequence" do
    # Timers schedule their own fire job, and the suite runs Sidekiq inline, so
    # without this a one-minute wait would fire during the example.
    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    def wait_lines
      convo.messages.where("metadata->>'source' = ?", "timer")
    end

    # The wait's chip is marked a wait (so the client doesn't ring it), and it
    # takes itself off screen once the held step has run. What ran posts its
    # own record, so the wait itself says nothing and pushes nothing.
    it "holds everything after the wait until the countdown fires, then clears the chip quietly", :aggregate_failures do
      client = turn!("start the printer, wait a minute, then tell Chelsea", [
        tell_call("c1", "Printer's on."),
        wait_call("c2", 60),
        tell_call("c3", "Preheating now."),
      ])
      timer = timers.first

      expect(relays.pluck(:body)).to eq(["Printer's on."])
      expect(timers.count).to eq(1)
      expect(timer_gates.count).to eq(1)
      expect(output_for(client, "c3")["status"]).to eq("queued")
      expect(Familiar::Timers.wait?(timer)).to be(true)
      expect(TimerSerializer.new(timer, viewer: user).as_json[:wait]).to be(true)

      Familiar::Timers.on_fired(timer)

      expect(relays.pluck(:body)).to eq(["Printer's on.", "Preheating now."])
      expect(timer_gates.first.reload).to be_decided
      expect(timer.reload.archived_at).to be_present
      expect(Familiar::Timers.live_for(user)).to be_empty
      expect(wait_lines).to be_empty
      expect(WebPushNotifications).not_to have_received(:send_to_familiar).with(
        hash_including(title: "Your next step is ready"),
      )
    end

    # A checklist does nothing until it's tapped, so this is the one wait that
    # tells them it's over.
    it "posts a checklist held behind a wait only once the wait is over, and says so", :aggregate_failures do
      turn!("wait a minute then add laundry", [wait_call("c1", 60), gate_call("c2", "Laundry")])

      expect(checklists).to be_empty

      Familiar::Timers.on_fired(timers.first)

      expect(checklists.count).to eq(1)
      expect(checklists.first.buttons.pluck("label")).to eq(["Laundry"])
      expect(wait_lines.pluck(:body)).to eq(["⏲ That's the wait - your next step is ready."])
      expect(WebPushNotifications).to have_received(:send_to_familiar).with(
        hash_including(title: "Your next step is ready"),
      )
    end

    it "runs the follow-up once even if the fire job is delivered twice" do
      turn!("wait a minute then tell Chelsea", [wait_call("c1", 60), tell_call("c2", "Done waiting.")])
      timer = timers.first

      2.times { Familiar::Timers.on_fired(timer) }

      expect(relays.count).to eq(1)
    end

    # An ordinary countdown is not a sequence: nothing parks behind it, and it
    # still rings and waits to be dealt with.
    it "leaves a plain countdown out of the way" do
      turn!("10 minute timer and tell Chelsea", [timer_call("c1", 600), tell_call("c2", "Timer's going.")])

      expect(relays.count).to eq(1)
      expect(timer_gates).to be_empty
      expect(Familiar::Timers.wait?(timers.first)).to be(false)
      expect(TimerSerializer.new(timers.first, viewer: user).as_json).not_to have_key(:wait)
    end

    it "nests a second wait instead of collapsing the two" do
      turn!("wait a minute, tell her, wait another, tell her again", [
        wait_call("c1", 60),
        tell_call("c2", "First."),
        wait_call("c3", 60),
        tell_call("c4", "Second."),
      ])

      expect(relays).to be_empty

      Familiar::Timers.on_fired(timers.first)

      expect(relays.pluck(:body)).to eq(["First."])
      expect(timers.count).to eq(2)

      Familiar::Timers.on_fired(timers.last)

      expect(relays.pluck(:body)).to eq(["First.", "Second."])
    end

    # A countdown that never starts can't hold anything, and silently swallowing
    # the rest of the sequence is worse than running it a minute early.
    it "runs the rest immediately when the wait itself fails to start" do
      allow(Familiar::Timers).to receive(:create!).and_raise(StandardError, "redis down")

      turn!("wait a minute then tell Chelsea", [wait_call("c1", 60), tell_call("c2", "Hi.")])

      expect(relays.count).to eq(1)
      expect(timer_gates).to be_empty
    end
  end

  # ---- the escape hatch ---------------------------------------------------

  it "does not advance the chain when the gate's own step fails" do
    summons = summons_for("Puppy Down")
    turn!("laundry then the summons", [gate_call("c1", "Laundry"), answer_call("c2", summons)])
    expect(checklists.first).to be_pending
    allow(Familiar::Talents).to receive(:dispatch).and_return({ ok: false, error: "nope" })

    Familiar::ProposalExecutor.perform(checklists.first.id, [1])

    expect(forms).to be_empty
  end

  # ---- level 2 never waits ------------------------------------------------

  it "runs a level-2 row on arrival even when a form was asked for first" do
    summons = summons_for("Puppy Down")
    list = create(:list, user: user, name: "Groceries")

    turn!("do the summons and put milk on groceries", [
      answer_call("c1", summons),
      { name: :add_list_item, call_id: "c2", arguments: { "list" => "Groceries", "item" => "Milk" } },
    ])

    expect(list.list_items.reload.pluck(:name)).to eq(["Milk"])
    expect(forms.count).to eq(1)
    expect(checklists.count).to eq(1)
  end

  # ---- rows written before the queue understood steps ---------------------

  it "still fires a queue stored in the old flat shape" do
    turn!("move it and tell her", [gate_call("c1", "Costco Run"), tell_call("c2", "Moved it.")])
    action = checklists.first
    flat   = action.talent_input["deferred"].flat_map { |step| step["calls"] }
    action.update!(talent_input: { "deferred" => flat })

    Familiar::ProposalExecutor.perform(action.id, [1])

    expect(relays.count).to eq(1)
  end

  # Steps chained onto a countdown that was already running: no second timer, the
  # original still rings, and the steps run when it does.
  describe "a step chained onto a timer already running" do
    let(:user)       { create(:user) }
    let!(:groceries) { create(:list, user: user, name: "Groceries") }
    let!(:convo)     {
      user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
    }
    let!(:pasta) { Familiar::Timers.create!(user: user, seconds: 600, label: "pasta", conversation: convo) }

    # The suite runs Sidekiq inline, so a countdown started here would fire during
    # the example.
    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    before {
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
      TimerFireWorker.clear
      convo.update_columns(familiar_theme: "byte")
    }

    def ask(body, calls)
      inbound = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: body)
      client  = FakeFamiliarClient.new([{ tool_calls: calls }, { text: "Will do." }])
      Familiar::Oracle::Turn.run!(inbound, client: client)
      client
    end

    def after_timer(match, call_id: "c1")
      { name: :set_timer, call_id: call_id, arguments: { "after_timer" => match, "then_continue" => true } }
    end

    def add_item(item, call_id: "c2")
      { name: :add_list_item, call_id: call_id, arguments: { "list" => "Groceries", "item" => item } }
    end

    def items
      ListItem.joins(:list).where(lists: { id: groceries.id }).pluck(:name)
    end

    def gates
      ConversationAction.where(user_id: user.id, talent_name: Familiar::ProposalBuilder::TIMER_GATE)
    end

    def fire!(timer)
      timer.update!(fired_at: Time.current)
      Familiar::Timers.on_fired(timer.reload)
    end

    def bodies
      convo.messages.order(:id).pluck(:body)
    end

    def output_for(client, call_id)
      outputs = client.calls.flat_map(&:input).select { |i| i[:type] == :function_call_output }
      JSON.parse(outputs.find { |o| o[:call_id] == call_id }[:output])
    end

    it "holds the step on the running timer without starting another", :aggregate_failures do
      ask("When the pasta timer's done, add parmesan to groceries", [after_timer("pasta"), add_item("parmesan")])

      expect(items).to be_empty
      expect(user.timers.count).to eq(1)
      expect(gates.pending.sole.talent_input["timer_id"]).to eq(pasta.id)
      expect(Familiar::Timers.wait?(pasta.reload)).to be(false)
      expect(bodies).to include("Byte will do the next step when the pasta timer is up ⏲")
    end

    it "rings the timer as usual and then runs the step", :aggregate_failures do
      ask("When the pasta timer's done, add parmesan to groceries", [after_timer("pasta"), add_item("parmesan")])

      fire!(pasta)

      expect(items).to eq(["parmesan"])
      expect(bodies).to include("⏲ Time's up - your pasta timer's done!")
      expect(pasta.reload.archived_at).to be_nil
    end

    it "runs everything chained on at different times, each once", :aggregate_failures do
      ask("When the pasta timer's done, add parmesan to groceries", [after_timer("pasta"), add_item("parmesan")])
      ask("After my timer, add basil to groceries too", [after_timer("mine"), add_item("basil")])

      fire!(pasta)
      Familiar::ProposalBuilder.resume_after!(pasta)

      expect(items).to contain_exactly("parmesan", "basil")
    end

    it "says what it won't do when the timer is cancelled first", :aggregate_failures do
      ask("When the pasta timer's done, add parmesan to groceries", [after_timer("pasta"), add_item("parmesan")])

      Familiar::Timers.stop!(pasta)

      expect(items).to be_empty
      expect(bodies.last).to match(/\AThe pasta timer was stopped, so I didn't go on to .*parmesan/i)
      expect(gates.pending).to be_empty
    end

    it "says the same for a wait Familiar started" do
      ask("Add milk to groceries in 5 minutes", [
        { name: :set_timer, call_id: "c1", arguments: { "seconds" => 300, "then_continue" => true } },
        add_item("milk"),
      ])
      wait = Timer.find(gates.pending.sole.talent_input["timer_id"])

      Familiar::Timers.stop!(wait)

      expect(bodies.last).to match(/\AThe timer was stopped, so I didn't go on to .*milk/i)
    end

    it "shows what's riding the timer to Familiar" do
      ask("When the pasta timer's done, add parmesan to groceries", [after_timer("pasta"), add_item("parmesan")])

      seen = Familiar::Context.send(:running_timers, user).sole
      expect(seen[:then]).to match(/parmesan/i)
    end

    it "refuses when nothing matches, and does the step nowhere", :aggregate_failures do
      Familiar::Timers.create!(user: user, seconds: 300, label: "tea", conversation: convo)
      client = ask("When the rice timer's done, add parmesan", [after_timer("rice"), add_item("parmesan")])

      expect(output_for(client, "c1")["error"]).to eq("no running timer matching \"rice\"")
      expect(gates).to be_empty
      expect(items).to be_empty
    end

    it "carries a step on a timer that starts later over to the real one, and runs it when that ends", :aggregate_failures do
      pasta.update!(archived_at: Time.current)
      later = Familiar::Timers.schedule!(user: user, starts_at: 10.minutes.from_now, seconds: 600, label: "bread", conversation: convo)
      ask("When the bread timer's done, add butter to groceries", [after_timer("bread"), add_item("butter")])

      real = Familiar::Timers.start_scheduled!(later)

      expect(gates.pending.sole.talent_input["timer_id"]).to eq(real.id)
      expect(bodies.last).not_to match(/was stopped/)
      expect(items).to be_empty

      fire!(real)

      expect(items).to eq(["butter"])
    end

    it "refuses a cycle, which has no end to wait for" do
      cycle = Familiar::TimerCycle.start!(user: user, conversation: convo, seconds: 1800, label: "focus")
      expect {
        Familiar::Talents::SetTimer.running_timer!(user, cycle.id.to_s)
      }.to raise_error(/goes round until it's tapped/)
    end
  end
end
