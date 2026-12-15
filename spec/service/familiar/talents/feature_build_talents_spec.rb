require "rails_helper"

# Starting a Feature Builder or a quick question by asking Familiar, the way
# `/feature` and `/q` start them when typed, and answering the question a
# running one asked.
RSpec.describe "build_feature, quick_question and answer_build" do
  let(:owner)  { User.me }
  let(:thread) {
    owner.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
  }
  let(:ctx) { Familiar::TalentContext.new(owner, conversation: thread) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(FeatureBuildStartWorker).to receive(:perform_async)
  end

  def run(name, payload)
    talent = Familiar::Talents[name]
    confirm = talent[:confirm].call(payload, ctx)
    talent[:receipt].call(talent[:execute].call(payload.merge(confirm[:resolved]), ctx), ctx)
  end

  it "starts a build of what they described, with its card in the thread", :aggregate_failures do
    receipt = run(:build_feature, { request: "a filter on the chore history for who did it" })

    build = FeatureBuild.last
    expect(build).to be_kind_feature
    expect(build.request).to eq("a filter on the chore history for who did it")
    expect(build.message.conversation).to eq(thread)
    expect(thread.messages.where(direction: :outbound)).to be_empty
    expect(receipt).to include("a filter on the chore history")
    expect(FeatureBuildStartWorker).to have_received(:perform_async).with(
      build.id,
      build.request,
    )
  end

  it "starts a quick session handed the question and the thread", :aggregate_failures do
    thread.messages.create!(
      user:      owner,
      direction: :outbound,
      state:     :sent,
      body:      "the briefing was late",
    )

    run(:quick_question, { question: "why was the briefing late?" })

    build = FeatureBuild.last
    expect(build).to be_kind_quick
    expect(build.request).to include(
      "Quick request: why was the briefing late?",
      "the briefing was late",
    )
    expect(FeatureBuildStartWorker).to have_received(:perform_async).with(
      build.id,
      "why was the briefing late?",
    )
  end

  it "refuses an empty one" do
    build = Familiar::Talents[:build_feature][:confirm]
    quick = Familiar::Talents[:quick_question][:confirm]

    expect { build.call({ request: " " }, ctx) }.to raise_error(/nothing/)
    expect { quick.call({ question: "" }, ctx) }.to raise_error(/nothing/)
  end

  it "is offered to the owner alone" do
    eve = create(:user)
    owner.grant_familiar_features!(:mac)
    eve.grant_familiar_features!(:mac)

    offered = ->(user) { Familiar::Talents.function_schemas(user: user.reload).pluck(:name) }

    expect(offered.call(owner)).to include(:build_feature, :quick_question)
    expect(offered.call(eve)).not_to include(:build_feature, :quick_question)
  end

  describe "answer_build" do
    before { ActiveStorage::Current.url_options = { host: "example.com", protocol: "https" } }
    after  { ActiveStorage::Current.url_options = nil }

    let(:user)   { owner }
    let(:talent) { Familiar::Talents[:answer_build] }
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

    def answer(payload)
      confirm  = talent[:confirm].call(payload, ctx)
      resolved = payload.merge(confirm[:resolved] || {})
      talent[:receipt].call(talent[:execute].call(resolved, ctx), ctx)
    end

    it "types the answer into the build's session" do
      sent = stub_request(:post, %r{/familiar/builder\z}).with(
        body: hash_including("action" => "message", "build_id" => build.id, "text" => "yes"),
      ).to_return(status: 200, body: "{}")

      expect(answer({ id: build.id, answer: "yes" })).to eq("Sent to dark mode 🛠️")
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

      expect(answer({ id: quick.id, answer: "Yep! Do it." })).to eq("Sent to Workout ping 🛠️")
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

      expect { answer({ id: build.id, answer: "yes" }) }.to raise_error(/no session is waiting/)
    end

    it "says so when the Mini doesn't take it" do
      stub_request(:post, %r{/familiar/builder\z}).to_return(status: 502)

      expect { answer({ id: build.id, answer: "yes" }) }.to raise_error(/couldn't reach the Mini/)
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
end
