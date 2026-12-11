require "rails_helper"

RSpec.describe Arcana::Health do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:now) { Time.zone.parse("2026-06-10 12:00") }
  let(:health) { described_class.new(user, now: now) }

  around { |example| travel_to(now) { example.run } }

  def make_spell(owner: user, ran_at: nil, **attrs)
    create(:spell, user: owner, last_cast_at: ran_at, **attrs)
  end

  def run!(spell, at:, status: :success, error: nil)
    payload = CastLogPayload.create!(code: spell.code, ctx: { error: error }) if error
    create(:cast_log, spell: spell, status: status, started_at: at, payload: payload)
  end

  def runs!(spell, count:, every:, ending:, status: :success)
    count.times { |i| run!(spell, at: ending - (i * every), status: status) }
  end

  def spells_in(bucket)
    health.public_send(bucket).map(&:spell)
  end

  describe "#failing" do
    it "lists a spell with a recent failed run, pointing at that run" do
      broken = make_spell
      run!(broken, at: now - 3.hours, status: :failed, error: "[2] [NoMethodError] nope")
      latest = run!(broken, at: now - 1.hour, status: :failed, error: "[4] [KeyError] key")
      healthy = make_spell
      run!(healthy, at: now - 1.hour)

      expect(spells_in(:failing)).to eq([broken])
      expect(health.failing.first).to have_attributes(failed_count: 2, cast_log_id: latest.id, recovered: false)
    end
  end

  describe "#silent" do
    it "flags a daily prophecy that has not run for three days, not one that ran today" do
      stalled = make_spell(attunement: nil, prophecy: "0 9 * * *", ran_at: now - 3.days)
      make_spell(attunement: nil, prophecy: "0 9 * * *", ran_at: now - 3.hours)

      expect(spells_in(:silent)).to eq([stalled])
      expect(health.silent.first).to have_attributes(reason: :prophecy, expected_every: 1.day.to_i)
    end

    it "flags an attuned spell quiet far past its own usual gap" do
      stopped = make_spell(attunement: "event:add", ran_at: now - 3.days)
      runs!(stopped, count: 10, every: 1.hour, ending: now - 3.days)
      steady = make_spell(attunement: "event:add", ran_at: now - 1.hour)
      runs!(steady, count: 10, every: 1.hour, ending: now - 1.hour)

      expect(spells_in(:silent)).to eq([stopped])
    end

    it "flags an attuned spell that has never run once it has had time to" do
      old = make_spell(attunement: "incant:hello", created_at: now - 10.days)
      make_spell(attunement: "incant:fresh", created_at: now - 1.day)

      expect(spells_in(:silent)).to eq([old])
    end

    it "never counts a disabled or archived spell, nor a sigil" do
      make_spell(attunement: nil, prophecy: "0 9 * * *", ran_at: now - 5.days, enabled: false)
      make_spell(attunement: nil, prophecy: "0 9 * * *", ran_at: now - 5.days, archived_at: now - 1.day)
      make_spell(attunement: "sigil(name:String)", created_at: now - 30.days)

      expect(health.silent).to be_empty
    end
  end

  describe "#noisy" do
    it "flags a spell running far above its trailing daily rate" do
      hot = make_spell
      runs!(hot, count: 14, every: 1.day, ending: now - 2.days)
      runs!(hot, count: 30, every: 30.minutes, ending: now - 5.minutes)
      steady = make_spell
      runs!(steady, count: 28, every: 12.hours, ending: now - 5.minutes)

      expect(spells_in(:noisy)).to eq([hot])
    end
  end

  describe "#orphans" do
    it "lists invoked scopes no enabled spell or lookout is attuned to" do
      make_spell(attunement: "garage:open")
      make_spell(attunement: "doorbell", enabled: false)
      create(:invocation_shape, user: user, scope: "garage")
      create(:invocation_shape, user: user, scope: "doorbell")
      create(:invocation_shape, user: user, scope: "stale", last_seen_at: now - 30.days)

      expect(health.orphans.map(&:scope)).to eq(["doorbell"])
    end
  end

  describe "scoping" do
    it "keeps to the spells and invocations this person can see, including ones shared with them" do
      theirs = make_spell(owner: other_user)
      run!(theirs, at: now - 1.hour, status: :failed)
      create(:invocation_shape, user: other_user, scope: "theirs")
      shared = make_spell(owner: other_user)
      SharedSpell.create!(spell: shared, user: user)
      run!(shared, at: now - 1.hour, status: :failed)

      expect(spells_in(:failing)).to eq([shared])
      expect(health.orphans).to be_empty
      expect(described_class.new(user, view_scope: :all, now: now).failing.map(&:spell)).to contain_exactly(theirs, shared)
    end
  end
end
