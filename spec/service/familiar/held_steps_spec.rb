require "rails_helper"

# "When the doggy door opens, quiet the house and turn the porch light on."
#
# One lookout that runs two things, said the way the model says anything: a
# `remind_when` carrying `then_run_rest`, then the two calls it would make to
# do them now. Those two must not happen now - one of them acts inside the
# turn and would otherwise have already run by the time the lookout existed -
# and they must come out the other side as the lookout's own steps.
RSpec.describe "Holding the rest of a reply behind a lookout" do
  let(:user) { create(:user) }
  let!(:sensor) {
    Spell.create!(
      user: user, name: "Doggy Door Log", attunement: "hass-sensor:device_name::doggy_door",
      code: "", enabled: true, familiar_enabled: true
    )
  }
  let!(:quiet) {
    Spell.create!(
      user: user, name: "Whisper Quiet", attunement: "whisper-quiet", description: "Drops the volume",
      code: "", enabled: true, familiar_enabled: true
    )
  }
  let!(:porch) {
    Spell.create!(
      user: user, name: "Porch Light On", attunement: "porch-light-on", description: "Turns the porch light on",
      code: "", enabled: true, familiar_enabled: true
    )
  }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(::Arcana).to receive(:invoke).and_return(true)
    Rails.cache.delete("arcana:wired_scopes:#{user.id}")
    convo.update_columns(familiar_theme: "byte", familiar_expression: "happy")
  end

  def lookout_call(id: "w1", **extra)
    {
      name:      :remind_when,
      call_id:   id,
      arguments: {
        "text"          => "Quieting down for the night.",
        "when"          => "custom",
        "attunement"    => "hass-sensor:device_name::doggy_door",
        "when_phrase"   => "when the doggy door opens",
        "then_run_rest" => true,
      }.merge(extra.transform_keys(&:to_s)),
    }
  end

  def spell_call(name, id:)
    { name: :cast_spell, call_id: id, arguments: { "name" => name } }
  end

  def run(calls, text: "When the doggy door opens, quiet the house and turn the porch light on")
    client = FakeFamiliarClient.new([{ tool_calls: calls }, { text: "Set - I'll do both when the doggy door opens." }])
    Familiar::Oracle::Turn.run!(convo.messages.create!(user: user, direction: :outbound, state: :sent, body: text), client: client)
    client
  end

  def outputs(client)
    rows = client.calls.flat_map { |c| c.input.select { |i| i[:type] == :function_call_output } }
    rows.uniq { |i| i[:call_id] }.to_h { |i| [i[:call_id], JSON.parse(i[:output])] }
  end

  it "runs nothing now, holds the calls as the lookout's steps in order, and runs them when it trips", :aggregate_failures do
    client = run([lookout_call, spell_call("Whisper Quiet", id: "t1"), spell_call("Porch Light On", id: "t2")])

    expect(::Arcana).not_to have_received(:invoke).with(user, anything, anything, anything)
    expect(outputs(client)["t1"]).to include("status" => "held")
    expect(outputs(client)["t2"]).to include("status" => "held")

    lookout = Lookout.where(user: user).last
    expect(lookout.kind).to eq("action")
    expect(lookout.run_steps.map { |s| s.dig("payload", "name") }).to eq(["Whisper Quiet", "Porch Light On"])
    expect(lookout.body).to eq("Quieting down for the night.")
    # Made one request's worth of rows, so they're one plan.
    expect(lookout.plan_id).to match(/\Ap\d+\z/)

    ran = nil
    allow(Familiar::ProposalBuilder).to receive(:run_markers!) { |args| ran = args }
    Familiar::LookoutMatcher.fire!(lookout)
    expect(ran[:markers].map { |m| m[:payload][:name] }).to eq(["Whisper Quiet", "Porch Light On"])
  end

  # The shape the model emits "turn the light on when I get home" in: the
  # thing to do first, the time phrase after it as a second deliverable.
  it "holds a do-it-now call that came just before the lookout" do
    run([spell_call("Porch Light On", id: "t1"), lookout_call])

    expect(::Arcana).not_to have_received(:invoke).with(user, anything, anything, anything)
    expect(Lookout.where(user: user).last.run_steps.map { |s| s.dig("payload", "name") }).to eq(["Porch Light On"])
  end

  it "holds calls from a later round too" do
    client = FakeFamiliarClient.new([
      { tool_calls: [lookout_call] },
      { tool_calls: [spell_call("Whisper Quiet", id: "t1")] },
      { text: "Done." },
    ])
    Familiar::Oracle::Turn.run!(convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "when the doggy door opens, quiet the house"), client: client)

    expect(Lookout.where(user: user).last.run_steps.size).to eq(1)
  end

  it "refuses a step that can't run, while they're still here" do
    client = run([lookout_call, spell_call("Teleporter", id: "t1")])

    expect(outputs(client)["t1"]).to include("status" => "failed")
  end

  it "refuses to hold steps behind a lookout that's also messaging someone" do
    client = run([lookout_call(notify: "Chelsea"), spell_call("Whisper Quiet", id: "t1")])

    expect(outputs(client)["t1"]).to include("status" => "failed")
  end

  # The lookout was also given one spell of its own to run. That spell is the
  # first thing it does, so it leads the steps rather than refusing them.
  it "makes a lookout's own run its first step" do
    client = run([lookout_call(run: "Whisper Quiet"), spell_call("Porch Light On", id: "t1")])

    expect(outputs(client)["t1"]).to include("status" => "held")
    lookout = Lookout.where(user: user).last
    expect(lookout.run_steps.map { |s| s.dig("payload", "name") }).to eq(["Whisper Quiet", "Porch Light On"])
  end

  it "lets lookups through - the model needs those now" do
    client = run([lookout_call, { name: :get_context, call_id: "g1", arguments: { "sections" => ["chores_all"] } }])

    expect(outputs(client)["g1"]["status"]).not_to eq("held")
  end

  describe "behind a timed reminder" do
    def remind_call
      {
        name:      :schedule_reminder,
        call_id:   "r1",
        arguments: { "text" => "Locking up.", "at" => 3.hours.from_now.iso8601, "then_run_rest" => true },
      }
    end

    it "stores them as what the reminder runs" do
      run([remind_call, spell_call("Whisper Quiet", id: "t1"), spell_call("Porch Light On", id: "t2")], text: "at 9 quiet the house and turn the porch light on")

      reminder = FamiliarReminder.where(user: user).last
      expect(reminder.action_calls.map { |c| c[:payload][:name] }).to eq(["Whisper Quiet", "Porch Light On"])
      expect(::Arcana).not_to have_received(:invoke).with(user, anything, anything, anything)
    end
  end
end
