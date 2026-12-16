require "rails_helper"

# The Lists service worker: what a lists page opens to after a deploy, with the
# app down, or with no connection at all.
RSpec.describe "Lists service worker" do
  let(:result) { JsRunner.output("spec/javascript/lists_worker_runner.js") }

  # Every build installs a new worker under a new cache, and the old one is
  # deleted when it activates. The phone has to come out of that with its lists.
  it "opens a list kept before a deploy once the phone goes offline" do
    expect(result["deploy_caches"]).to eq(["lists-v2"])
    expect(result["deploy_list"]).to include("status" => 200)
    expect(result["deploy_list"]["body"]).to include("groceries v1")
    expect(result["deploy_kept"]).to include("/assets/application-v1.js")
  end

  it "keeps the new build's index when the new worker installs" do
    expect(result["deploy_index"]["body"]).to include("all lists v2")
  end

  # The page's own script draws the asked-for list from the device's copy.
  it "opens another kept lists page rather than the proxy's error page while the app is down" do
    expect(result["unopened_server_down"]).to include("status" => 200)
    expect(result["unopened_server_down"]["body"]).to include("all lists v1")
  end

  it "answers a connection that never responds with a page that keeps trying" do
    expect(result["hanging_unkept"]).to include("answered" => true, "status" => 503)
    expect(result["hanging_unkept"]["body"]).to include("Can't reach the server")
  end
end
