require "rails_helper"

RSpec.describe Arcana::Runes::Interview do
  let(:owner) { User.me }
  let(:code) {
    <<~ARCANA
      out = Interview.prep(123)::Hash
      started = out.get("started")::Boolean
      state = out.get("state")::String
    ARCANA
  }
  let(:other) { FactoryBot.create(:user) }

  def run(user, code, auth: nil, auth_id: nil)
    ::Arcana.cast(user, code, {}, auth: auth, auth_id: auth_id)
  end

  def value(ctx, name)
    ctx.ctx[:vars][name][:value]
  end

  it "validates Interview.prep Arcana" do
    expect { Arcana::Validator.validate!(code) }.not_to raise_error
  end

  describe "#prep" do
    it "hands the agenda row to the prep and reports that it started" do
      expect(InterviewBrief).to receive(:dispatch).with(owner, 123).and_return(:sent)

      ctx = run(owner, code)
      expect(value(ctx, :started)).to be(true)
      expect(value(ctx, :state)).to eq("sent")
    end

    # The attunement casts a wide net on purpose - anything with "interview" in
    # the title - so "nothing to prep here" is an ordinary answer and has to be
    # readable as one rather than looking like a failure.
    it "says which branch it took when there was nothing to prep" do
      allow(InterviewBrief).to receive(:dispatch).and_return(:not_an_interview)

      ctx = run(owner, code)
      expect(value(ctx, :started)).to be(false)
      expect(value(ctx, :state)).to eq("not_an_interview")
    end

    # A raise would abort the whole spell. An interview is the one hour where a
    # half-run automation is worst, but it must never read as success either.
    it "reports a failure rather than raising" do
      allow(InterviewBrief).to receive(:dispatch).and_raise("the Mac is asleep")

      ctx = run(owner, code)
      expect(value(ctx, :started)).to be(false)
      expect(value(ctx, :state)).to eq("the Mac is asleep")
    end

    it "refuses anyone but the owner without starting a session" do
      expect(InterviewBrief).not_to receive(:dispatch)

      ctx = run(other, code)
      expect(value(ctx, :started)).to be(false)
    end
  end

  # A shared spell runs as its OWNER, so `@casting.user` is him no matter who set it
  # off - and this reaches his own machine. These are the cases the owner check
  # alone lets straight through; same table as [Mac], now shared with it.
  describe "#prep when someone else set off a spell of his" do
    before { allow(InterviewBrief).to receive(:dispatch).and_return(:sent) }

    # FireDueAgendaInvocationsWorker fires as `item.user`, so an interview on HER
    # calendar could match a spell of his that is shared with her. An
    # actor-bearing cast that cannot name its actor is refused too.
    it "refuses another person's Cast, companion, or agenda item, and an unnamed actor" do
      item = FactoryBot.create(:agenda_item, agenda: FactoryBot.create(:agenda, user: other))
      [[:cast, other.id], [:familiar, other.id], [:agenda, item.id], [:cast, nil]].each do |auth, auth_id|
        ctx = run(owner, code, auth: auth, auth_id: auth_id)
        expect(value(ctx, :started)).to be(false), "#{auth}/#{auth_id.inspect}"
      end
      expect(InterviewBrief).not_to have_received(:dispatch)
    end

    # The -60 minute vow arrives with no acting person at all, so the owner
    # check is the whole answer.
    it "still allows his own Cast, the invocation, and prophecy" do
      [[:cast, owner.id], [:invoke, 1234], [:prophecy, nil]].each do |auth, auth_id|
        ctx = run(owner, code, auth: auth, auth_id: auth_id)
        expect(value(ctx, :started)).to be(true), "#{auth}/#{auth_id.inspect}"
      end
    end
  end

  describe "the spells that use it" do
    let(:vow_code) {
      <<~ARCANA
        *evt = Universal.input_data()::AgendaItem
        itemId = evt.id()::Numeric
        data = Hash.new({
          k1 = Keyval.new("id", itemId)::Keyval
        })::Hash
        prep = Universal.vow_for(evt, "interview-prep", -60, "minutes", "interview-prep", data)::Vow
        join = Universal.vow_for(evt, "interview-join", -2, "minutes", "interview-join", data)::Vow
      ARCANA
    }

    let(:prep_code) {
      <<~ARCANA
        *input = Universal.input_data()::Hash
        itemId = input.get("id")::Numeric
        out = Interview.prep(itemId)::Hash
      ARCANA
    }

    let(:join_code) {
      <<~ARCANA
        *input = Universal.input_data()::Hash
        itemId = input.get("id")::Numeric
        out = Interview.headsUp(itemId)::Hash
      ARCANA
    }

    it "validates all three" do
      expect { Arcana::Validator.validate!(vow_code) }.not_to raise_error
      expect { Arcana::Validator.validate!(prep_code) }.not_to raise_error
      expect { Arcana::Validator.validate!(join_code) }.not_to raise_error
    end

    # An hour before, and it has to FOLLOW the event: an interview moved by an
    # hour is the commonest thing that happens to one.
    it "hangs a -60 minute vow off the event, carrying its id through to the prep" do
      agenda = FactoryBot.create(:agenda, user: owner)
      item = FactoryBot.create(
        :agenda_item,
        agenda: agenda, kind: :event, name: "Interview: Bluestaq",
        start_at: 3.days.from_now, end_at: 3.days.from_now + 1.hour
      )

      ::Arcana.cast(owner, vow_code, { id: item.id })
      vow = owner.vows.find_by(source_item_id: item.id, name: "interview-prep")

      expect(vow.invoke).to eq("interview-prep")
      expect(vow.execute_at).to be_within(1.second).of(item.start_at - 1.hour)
      expect(vow.data["id"]).to eq(item.id)

      expect(InterviewBrief).to receive(:dispatch).with(owner, item.id)
      ::Arcana.cast(owner, prep_code, { timestamp: vow.execute_at }.merge(vow.data))
    end

    it "makes no vow for an interview already inside the hour" do
      agenda = FactoryBot.create(:agenda, user: owner)
      item = FactoryBot.create(
        :agenda_item,
        agenda: agenda, kind: :event, name: "Interview: Bluestaq",
        start_at: 20.minutes.from_now, end_at: 50.minutes.from_now
      )

      ::Arcana.cast(owner, vow_code, { id: item.id })

      expect(owner.vows.where(source_item_id: item.id, name: "interview-prep")).to be_empty
    end

    # The brief's hour being gone says nothing about the two minutes: an
    # interview booked at short notice still wants its link.
    it "hangs a -2 minute heads-up off the same event, even inside the hour" do
      agenda = FactoryBot.create(:agenda, user: owner)
      item = FactoryBot.create(
        :agenda_item,
        agenda: agenda, kind: :event, name: "Interview: Bluestaq",
        start_at: 20.minutes.from_now, end_at: 50.minutes.from_now
      )

      ::Arcana.cast(owner, vow_code, { id: item.id })
      vow = owner.vows.find_by(source_item_id: item.id, name: "interview-join")

      expect(vow.invoke).to eq("interview-join")
      expect(vow.execute_at).to be_within(1.second).of(item.start_at - 2.minutes)
      expect(vow.data["id"]).to eq(item.id)

      expect(InterviewBrief::HeadsUp).to receive(:dispatch).with(owner, item.id).and_return(:link)
      ctx = ::Arcana.cast(owner, join_code, { timestamp: vow.execute_at }.merge(vow.data))
      expect(value(ctx, :out)).to eq({ "sent" => true, "state" => "link" })
    end
  end

  describe "#headsUp" do
    let(:code) {
      <<~ARCANA
        out = Interview.headsUp(123)::Hash
        sent = out.get("sent")::Boolean
        state = out.get("state")::String
      ARCANA
    }

    it "reports the link or phone branch as sent" do
      expect(InterviewBrief::HeadsUp).to receive(:dispatch).with(owner, 123).and_return(:phone)

      ctx = run(owner, code)
      expect(value(ctx, :sent)).to be(true)
      expect(value(ctx, :state)).to eq("phone")
    end

    it "says nothing was sent for an onsite" do
      allow(InterviewBrief::HeadsUp).to receive(:dispatch).and_return(:in_person)

      ctx = run(owner, code)
      expect(value(ctx, :sent)).to be(false)
      expect(value(ctx, :state)).to eq("in_person")
    end

    it "refuses another person pressing Cast on a shared spell" do
      expect(InterviewBrief::HeadsUp).not_to receive(:dispatch)

      ctx = run(owner, code, auth: :cast, auth_id: other.id)
      expect(value(ctx, :sent)).to be(false)
    end
  end
end
