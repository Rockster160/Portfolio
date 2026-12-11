require "rails_helper"

RSpec.describe "answer_build" do
  before { ActiveStorage::Current.url_options = { host: "example.com", protocol: "https" } }
  after  { ActiveStorage::Current.url_options = nil }

  let(:user)   { User.me }
  let(:talent) { Familiar::Talents[:answer_build] }
  let(:ctx)    { Familiar::TalentContext.new(user) }
  let!(:build) {
    FeatureBuild.create!(
      user:     user,
      status:   :running,
      title:    "dark mode",
      request:  "add dark mode",
      question: "Dark by default?",
      asked_at: Time.current,
    )
  }

  def run(payload)
    confirm  = talent[:confirm].call(payload, ctx)
    resolved = payload.merge(confirm[:resolved] || {})
    talent[:receipt].call(talent[:execute].call(resolved, ctx), ctx)
  end

  it "types the answer into the build's session" do
    sent = stub_request(:post, %r{/familiar/builder\z}).with(
      body: hash_including("action" => "message", "build_id" => build.id, "text" => "yes"),
    ).to_return(status: 200, body: "{}")

    expect(run({ id: build.id, answer: "yes" })).to eq("Sent to dark mode 🛠️")
    expect(sent).to have_been_requested
    expect(build.reload.question).to be_nil
  end

  it "sends the images on the message being answered along with it" do
    convo = user.conversations.create!(name: :Familiar, mode: :familiar)
    message = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "like this")
    message.files.attach(io: StringIO.new("png"), filename: "mock.png", content_type: "image/png")
    sent = stub_request(:post, %r{/familiar/builder\z}).with { |request|
      attachments = JSON.parse(request.body)["attachments"].to_a
      attachments.map { |image| image["filename"] } == ["mock.png"] && attachments.first["url"].present?
    }.to_return(status: 200, body: "{}")
    in_thread = Familiar::TalentContext.new(user, conversation: convo)

    confirm = talent[:confirm].call({ id: build.id, answer: "like this" }, in_thread)
    talent[:execute].call({ answer: "like this" }.merge(confirm[:resolved]), in_thread)

    expect(sent).to have_been_requested
  end

  it "types an answer into a /q whose last turn is waiting on one" do
    quick = FeatureBuild.create!(
      user: user, status: :running, kind: :quick, title: "Workout ping",
      request: "Quick request: ping me", question: "1. Should I start a /feature for it?", asked_at: Time.current
    )
    sent = stub_request(:post, %r{/familiar/builder\z}).with(
      body: hash_including("action" => "message", "build_id" => quick.id, "text" => "Yep! Do it."),
    ).to_return(status: 200, body: "{}")

    expect(run({ id: quick.id, answer: "Yep! Do it." })).to eq("Sent to Workout ping 🛠️")
    expect(sent).to have_been_requested
  end

  it "sends no images when the message being answered has none" do
    convo = user.conversations.create!(name: :Familiar, mode: :familiar)
    convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "yes")
    in_thread = Familiar::TalentContext.new(user, conversation: convo)

    expect(talent[:confirm].call({ id: build.id, answer: "yes" }, in_thread)[:resolved]).not_to have_key(:message_id)
  end

  it "refuses a build that isn't asking anything" do
    build.update!(question: nil, asked_at: nil)

    expect { run({ id: build.id, answer: "yes" }) }.to raise_error(/no session is waiting/)
  end

  it "says so when the Mini doesn't take it" do
    stub_request(:post, %r{/familiar/builder\z}).to_return(status: 502)

    expect { run({ id: build.id, answer: "yes" }) }.to raise_error(/couldn't reach the Mini/)
    expect(build.reload.question).to eq("Dark by default?")
  end

  describe "the turn's glance" do
    let(:turn) {
      Familiar::Oracle::Turn.allocate.tap { |turn| turn.instance_variable_set(:@user, user) }
    }

    def holding_mac(held)
      allow(Familiar::Features).to receive(:enabled?).and_call_original
      allow(Familiar::Features).to receive(:enabled?).with(user, :mac).and_return(held)
    end

    it "carries the build while it's asking" do
      holding_mac(true)

      expect(turn.send(:builds_asking)).to eq([{ id: build.id, title: "dark mode", asked: "Dark by default?" }])
    end

    it "carries a /q whose last turn is waiting, and marks the one said last in the thread" do
      holding_mac(true)
      convo = user.conversations.create!(name: :Familiar, mode: :familiar)
      quick = FeatureBuild.create!(
        user: user, conversation: convo, status: :running, kind: :quick, title: "Workout ping",
        request: "Quick request: ping me", question: "1. Should I start a /feature for it?", asked_at: Time.current
      )
      FeatureBuilder.say(convo, quick.card(quick.question), feature_build_id: quick.id)
      inbound = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Yep! Do it.")
      turn.instance_variable_set(:@conversation, convo)
      turn.instance_variable_set(:@inbound, inbound)

      expect(turn.send(:builds_asking)).to include(
        { id: quick.id, title: "Workout ping", asked: "1. Should I start a /feature for it?", said_last: true },
      )
    end

    it "leaves it out for anyone without the Mac" do
      holding_mac(false)

      expect(turn.send(:builds_asking)).to be_nil
    end
  end
end
