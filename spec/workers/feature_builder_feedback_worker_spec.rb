require "rails_helper"

RSpec.describe FeatureBuilderFeedbackWorker do
  let(:user)  { create(:user) }
  let(:build) { FeatureBuild.create!(user: user, title: "Dark mode", request: "dark mode") }

  before { allow(described_class).to receive(:perform_in) }

  def comment(text)
    travel_to(1.minute.ago) { FeatureBuilder.feedback!(build, text) }
  end

  it "types the gathered feedback into the session as one message" do
    sent = stub_request(:post, %r{/familiar/builder\z}).with(
      body: hash_including("action" => "message", "build_id" => build.id),
    ).to_return(status: 200, body: "{}")
    comment("Rename the method")
    comment("Add a spec")

    described_class.new.perform(build.id)

    expect(sent.with { |request| request.body.include?("Rename the method") && request.body.include?("Add a spec") })
      .to have_been_requested.once
    expect(build.reload.feedback).to be_empty
  end

  it "hands the Mini the comments the feedback came from, so their reactions can follow it" do
    sent = stub_request(:post, %r{/familiar/builder\z}).to_return(status: 200, body: "{}")
    allow(FeatureBuildReactionWorker).to receive(:perform_async)
    travel_to(1.minute.ago) {
      FeatureBuilder.feedback!(build, "Rename it", subject: { id: 7, node_id: "PRRC_seven" })
    }

    described_class.new.perform(build.id)

    expect(sent.with { |request|
      JSON.parse(request.body)["subjects"] == [{ "id" => 7, "node_id" => "PRRC_seven" }]
    }).to have_been_requested.once
  end

  it "turns 👀 into 👎 on comments whose build ended before they reached it" do
    allow(FeatureBuildReactionWorker).to receive(:perform_async)
    travel_to(1.minute.ago) {
      FeatureBuilder.feedback!(build, "Rename it", subject: { id: 7, node_id: "PRRC_seven" })
    }
    build.update!(status: :finished)

    described_class.new.perform(build.id)

    expect(FeatureBuildReactionWorker).to have_received(:perform_async).with(
      build.id,
      [{ "id" => 7, "node_id" => "PRRC_seven" }],
      "thumbs_down",
    )
    expect(build.reload.feedback).to be_empty
  end

  it "keeps the feedback and tries again later when the Mini doesn't answer" do
    comment("Rename the method")

    described_class.new.perform(build.id)

    expect(build.reload.feedback.length).to eq(1)
    expect(described_class).to have_received(:perform_in).with(described_class::RETRY_IN, build.id)
  end
end
