require "rails_helper"

# One request, several rows - a lookout, a reminder, the rule that stops it -
# seen, changed and cancelled as one thing.
RSpec.describe "Familiar plans" do
  let(:user) { create(:user) }
  let!(:sensor) {
    Spell.create!(
      user: user, name: "Garage Log", attunement: "hass-sensor:device_name::garage_door",
      code: "", enabled: true, familiar_enabled: true
    )
  }
  let!(:quiet) {
    Spell.create!(
      user: user, name: "Whisper Quiet", attunement: "whisper-quiet", description: "Drops the volume",
      code: "", enabled: true, familiar_enabled: true
    )
  }
  let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar", last_message_at: Time.current) }
  let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(::Arcana).to receive(:invoke).and_return(true)
    Rails.cache.delete("arcana:wired_scopes:#{user.id}")
  end

  def message
    convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok")
  end

  def garage_lookout(**extra)
    {
      talent_name: :remind_when,
      payload:     {
        text:        "🚪 The garage just opened.",
        when:        "custom",
        attunement:  "hass-sensor:device_name::garage_door",
        when_phrase: "when the garage opens",
        repeat:      true,
        **extra,
      },
    }
  end

  def midnight_check(at: 4.hours.from_now)
    { talent_name: :schedule_reminder, payload: { text: "Is the garage shut?", at: at.iso8601 } }
  end

  def set_up!(*markers)
    Familiar::ProposalBuilder.create(user: user, message: message, markers: markers)
  end

  def edit(**args)
    talent = Familiar::Talents[:edit_plan]
    payload, errors = Familiar::Talents.validate_payload(talent, args)
    raise errors.join("; ") if errors.any?

    resolved = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])
    talent[:execute].call(resolved, ctx)
  end

  describe "making one" do
    it "puts every row from one reply in the same plan, tagged in context", :aggregate_failures do
      set_up!(garage_lookout, midnight_check)

      ids = [Lookout.last.plan_id, FamiliarReminder.last.plan_id]
      expect(ids.uniq.length).to eq(1)
      expect(ids.first).to be_present

      context = Familiar::Context.build(user, convo)
      expect(context[:upcoming_reminders].first[:plan]).to eq(ids.first)
      expect(context[:active_lookouts].first[:plan]).to eq(ids.first)
    end

    it "keeps two replies' rows apart" do
      set_up!(garage_lookout)
      set_up!(midnight_check)

      expect(Lookout.last.plan_id).not_to eq(FamiliarReminder.last.plan_id)
    end
  end

  describe "changing one" do
    before { set_up!(garage_lookout, midnight_check) }

    let(:plan_id) { Lookout.last.plan_id }

    it "finds it by words from any part and moves every timed part by a shift" do
      was = FamiliarReminder.last.fire_at

      edit(plan: "garage shut", shift: "+1h")

      expect(FamiliarReminder.last.fire_at).to be_within(1.second).of(was + 1.hour)
    end

    it "aims at one part by its own id" do
      edit(plan: Lookout.last.id.to_s, only_if: [{ days: "weekdays" }].to_json)

      expect(Lookout.last.condition).to be_present
      expect(FamiliarReminder.last.condition).to be_nil
    end

    it "puts one condition on every part that acts, and clears it with an empty list", :aggregate_failures do
      edit(plan: plan_id, only_if: [{ after: "22:00", before: "06:00" }].to_json)

      expect(Lookout.last.condition).to include("kind" => "time", "after" => "22:00")
      expect(FamiliarReminder.last.condition).to include("kind" => "time")

      edit(plan: plan_id, only_if: "[]")
      expect(Lookout.last.condition).to be_nil
    end

    it "changes what the lookout waits for" do
      Spell.create!(user: user, name: "Door Log", attunement: "hass-sensor:device_name::front_door", code: "", enabled: true, familiar_enabled: true)
      Rails.cache.delete("arcana:wired_scopes:#{user.id}")

      edit(plan: plan_id, when: "custom", attunement: "hass-sensor:device_name::front_door", when_phrase: "when the front door opens")

      expect(Lookout.last.attunement).to eq("hass-sensor:device_name::front_door")
      expect(Lookout.last.metadata["human_when"]).to include("front door")
    end

    it "makes the lookout run steps instead of speaking" do
      edit(plan: Lookout.last.id.to_s, steps: [{ talent_name: "cast_spell", payload: { name: "Whisper Quiet" } }].to_json)

      expect(Lookout.last.kind).to eq("action")
      expect(Lookout.last.run_steps.first.dig("payload", "name")).to eq("Whisper Quiet")
    end

    # Two parts speak, so "change the wording" doesn't say which.
    it "refuses wording that could mean either part, or a shift into the past, before anything moves", :aggregate_failures do
      was = FamiliarReminder.last.fire_at

      expect { edit(plan: plan_id, text: "Garage!") }.to raise_error(RuntimeError)
      expect { edit(plan: plan_id, shift: "-5h") }.to raise_error(/in the past/)
      expect(FamiliarReminder.last.fire_at).to eq(was)
      expect(Lookout.last.body).to eq("🚪 The garage just opened.")
    end

    it "puts every part back when dispelled" do
      was = FamiliarReminder.last.fire_at
      result = edit(plan: plan_id, shift: "+1h", only_if: [{ after: "22:00" }].to_json)

      result[:reverts].each { |rv| Familiar::Reverter.call(JSON.parse(rv.to_json)) }

      expect(FamiliarReminder.last.fire_at).to be_within(1.second).of(was)
      expect(Lookout.last.condition).to be_nil
    end

    it "removes the whole thing" do
      edit(plan: plan_id, cancel: true)

      expect(Lookout.where(user: user)).to be_empty
      expect(FamiliarReminder.where(user: user)).to be_empty
    end
  end

  describe "a lookout gated on the rest of the rule" do
    before { allow(Familiar::CompanionDelivery).to receive(:deliver_prompt) }

    def night_lookout!
      set_up!(garage_lookout(repeat: false, only_if: [{ after: "22:00", before: "06:00" }].to_json))
      Lookout.last
    end

    def at(clock, &block)
      travel_to(Time.find_zone("America/Denver").parse("2026-10-23 #{clock}"), &block)
    end

    # The garage opened, but not after ten - only half of what it waits for -
    # so a one-shot stays armed.
    it "stays armed outside the window and fires inside it", :aggregate_failures do
      lookout = night_lookout!

      at("15:00") { Familiar::LookoutMatcher.fire!(lookout) }
      expect(lookout.reload.fired_at).to be_nil
      expect(lookout.last_fired_at).to be_nil

      at("23:00") { Familiar::LookoutMatcher.fire!(lookout) }
      expect(lookout.reload.fired_at).to be_present
    end

    it "leaves a chip saying why, once an hour at most" do
      lookout = night_lookout!
      chips = -> { convo.messages.where("metadata->>'talent_name' = 'schedule_condition'").count }

      at("15:00") { Familiar::LookoutMatcher.fire!(lookout) }
      at("15:10") { Familiar::LookoutMatcher.fire!(lookout.reload) }
      expect(chips.call).to eq(1)

      at("16:30") { Familiar::LookoutMatcher.fire!(lookout.reload) }
      expect(chips.call).to eq(2)
    end
  end
end
