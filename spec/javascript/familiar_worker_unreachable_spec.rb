require "rails_helper"

# A hearth opened with nothing cached while the server can't be reached (mid
# deploy, wifi gone) gets a page that keeps trying, not the browser's own error,
# which a wall screen would sit on until somebody reloaded it.
RSpec.describe "Familiar worker with no server and no cache" do
  let(:result) { JsRunner.output("spec/javascript/familiar_worker_unreachable_runner.js") }

  it "answers with a page that says so and tries again" do
    expect(result).to include("status" => 503, "says" => true, "retries" => true)
    expect(result["type"]).to start_with("text/html")
  end
end
