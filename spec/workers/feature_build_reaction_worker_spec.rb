require "rails_helper"

RSpec.describe FeatureBuildReactionWorker do
  let(:subjects) { [{ "id" => 7, "node_id" => "PRRC_seven" }] }

  it "asks the Mini to set the reaction" do
    reacted = stub_request(:post, %r{/familiar/builder\z}).with(
      body: hash_including("action" => "react", "reaction" => "thumbs_down", "subjects" => subjects),
    ).to_return(status: 200, body: "{}")

    described_class.new.perform(1, subjects, "thumbs_down")

    expect(reacted).to have_been_requested
  end

  it "fails so Sidekiq tries again when the Mini couldn't set it" do
    stub_request(:post, %r{/familiar/builder\z}).to_return(status: 502, body: "{}")

    expect { described_class.new.perform(1, subjects, "thumbs_down") }.to raise_error(/didn't set thumbs_down/)
  end
end
