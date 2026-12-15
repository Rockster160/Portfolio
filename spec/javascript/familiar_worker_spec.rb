require "rails_helper"

# The Familiar service worker: what a push does to the app-icon badge and the
# banner, and what a page load gets when the network can't help.
RSpec.describe "Familiar service worker" do
  let(:result) { JsRunner.output("spec/javascript/familiar_worker_runner.js") }

  describe "a push" do
    let(:acted) { result["push"] }

    # The page owns the badge while it is on screen: a server count includes the
    # thread being read. The banner still shows, because a push handler that
    # shows nothing breaks the `userVisibleOnly` promise and WebKit revokes the
    # subscription; the server already left out devices reading the thread.
    it "leaves the badge alone while the app is open and looked at, and shows the banner" do
      expect(acted["app_open"]).to include("badgeSet" => nil, "badgeCleared" => false)
      expect(acted["app_open"]["notified"]).to include("title" => "Kettle's done")
    end

    # A window that exists but isn't being looked at has seen nothing, and a
    # closed app has nothing else that could set the count.
    it "sets the badge from the push count while the app is backgrounded or closed" do
      expect(acted["app_backgrounded"]["badgeSet"]).to eq(6)
      expect(acted["app_backgrounded"]["notified"]).to include("title" => "Kettle's done")
      expect(acted["app_closed"]["badgeSet"]).to eq(6)
    end

    # `parseInt(undefined)` is NaN, and NaN > 0 is false, so a push with no
    # count at all has to land on the clear too.
    it "clears the badge when the count is zero or missing, rather than leaving the old number" do
      expect(acted["cleared_when_zero"]).to include("badgeCleared" => true, "badgeSet" => nil)
      expect(acted["no_count"]["badgeCleared"]).to be(true)
    end
  end

  describe "a page load" do
    # The chat keeps the open thread in its address, so a reload on a weak
    # signal opens from the phone's copy rather than waiting on the network.
    it "answers a thread's address from the cached shell without waiting on the network" do
      expect(result["thread_offline"]).to include("answered" => true)
      expect(result["thread_offline"]["body"]).to include("cached shell")
    end

    # A wall screen would otherwise sit on the browser's own error page until
    # somebody reloaded it.
    it "answers a hearth with nothing cached and no server with a page that keeps trying" do
      page = result["hearth_unreachable"]

      expect(page).to include("status" => 503)
      expect(page["type"]).to start_with("text/html")
      expect(page["body"]).to include("Can't reach the server", "location.reload()")
    end
  end
end
