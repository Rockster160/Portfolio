require "rails_helper"

RSpec.describe Arcana::Runes::Mac do
  let(:owner)  { User.me }
  let(:other)  { FactoryBot.create(:user) }

  def run(user, code, auth: nil, auth_id: nil)
    ::Arcana.cast(user, code, {}, auth: auth, auth_id: auth_id)
  end

  def value(ctx, name)
    ctx.ctx[:vars][name][:value]
  end

  # schema.txt is a flat file, so the enum can't be derived from the registry it
  # mirrors. This is what makes a new Mac command that skipped the schema loud
  # instead of merely unreachable from the Arcana editor.
  it "lists exactly MacAgent::MAC_COMMANDS in the [Mac] schema enum" do
    line = File.readlines(Arcana::Validator.schema_path).each_cons(2).detect { |a, _b|
      a.match?(/^\[Mac\]/)
    }&.last
    names = line.to_s[/\[(.*?)\]/, 1].to_s.scan(/"([^"]+)"/).flatten.map(&:to_sym)

    expect(names).to eq(MacAgent::MAC_COMMANDS.keys)
  end

  it "validates Mac.run Arcana" do
    code = <<~'ARCANA'
      out = Mac.run("dark_monitors")::Hash
    ARCANA
    expect { Arcana::Validator.validate!(code) }.not_to raise_error
  end

  describe "#run" do
    it "sends the command name to the Mac and returns its answer" do
      expect(MacAgent).to receive(:run_command).with("dark_monitors").and_return(
        { ok: true, name: "dark_monitors", output: "", exit_status: 0 },
      )

      ctx = run(owner, <<~'ARCANA')
        out = Mac.run("dark_monitors")::Hash
        ok = out.get("ok")::Boolean
      ARCANA
      expect(value(ctx, :ok)).to be(true)
    end

    it "keeps the command's output reachable" do
      allow(MacAgent).to receive(:run_command).and_return(
        { ok: true, name: "mac_ping", output: "awake on Desk at 9:04 AM", exit_status: 0 },
      )

      ctx = run(owner, <<~'ARCANA')
        res = Mac.run("mac_ping")::Hash
        said = res.get("output")::String
      ARCANA
      expect(value(ctx, :said)).to eq("awake on Desk at 9:04 AM")
    end

    # A raise here would abort the whole spell; an unreachable Mac shouldn't take
    # the rest of an automation with it, but it must never read as success.
    it "reports a sleeping Mac as a failure rather than raising" do
      allow(MacAgent).to receive(:run_command).and_raise("couldn't reach the laptop - it may be asleep")

      ctx = run(owner, <<~'ARCANA')
        out = Mac.run("dark_monitors")::Hash
        ok = out.get("ok")::Boolean
        why = out.get("error")::String
      ARCANA
      expect(value(ctx, :ok)).to be(false)
      expect(value(ctx, :why)).to eq("couldn't reach the laptop - it may be asleep")
    end

    it "refuses anyone but the owner without touching the Mac" do
      expect(MacAgent).not_to receive(:run_command)

      ctx = run(other, <<~'ARCANA')
        out = Mac.run("dark_monitors")::Hash
        ok = out.get("ok")::Boolean
      ARCANA
      expect(value(ctx, :ok)).to be(false)
    end
  end

  # A shared spell runs as its OWNER, so `@casting.user` is me no matter who set it
  # off. These are the cases the owner check alone lets straight through.
  describe "#run when someone else set off a spell of mine" do
    let(:code) {
      <<~'ARCANA'
        out = Mac.run("dark_monitors")::Hash
        ok = out.get("ok")::Boolean
      ARCANA
    }

    before { allow(MacAgent).to receive(:run_command).and_return({ ok: true }) }

    # FireDueAgendaInvocationsWorker fires as `item.user`, so an item on HER
    # calendar can match a spell of mine that's shared with her.
    it "refuses another person's Cast, companion, or agenda item, and an unnamed actor" do
      item = FactoryBot.create(:agenda_item, agenda: FactoryBot.create(:agenda, user: other))
      [[:cast, other.id], [:familiar, other.id], [:agenda, item.id], [:cast, nil]].each do |auth, auth_id|
        ctx = run(owner, code, auth: auth, auth_id: auth_id)
        expect(value(ctx, :ok)).to be(false), "#{auth}/#{auth_id.inspect}"
      end
      expect(MacAgent).not_to have_received(:run_command)
    end

    # `prophecy` and `words` carry no acting person, so the owner check is the
    # whole answer for them.
    it "still allows my own agenda item, Cast, companion, prophecy and voice command" do
      item = FactoryBot.create(:agenda_item, agenda: FactoryBot.create(:agenda, user: owner))
      [[:agenda, item.id], [:cast, owner.id], [:familiar, owner.id], [:prophecy, nil], [:words, nil]].each do |auth, auth_id|
        ctx = run(owner, code, auth: auth, auth_id: auth_id)
        expect(value(ctx, :ok)).to be(true), "#{auth}/#{auth_id.inspect}"
      end
    end
  end
end
