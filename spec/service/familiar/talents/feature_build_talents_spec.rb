require "rails_helper"

# Starting a Feature Builder or a quick question by asking Familiar, the way
# `/feature` and `/q` start them when typed.
RSpec.describe "build_feature and quick_question" do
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
end
