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
    it "answers a thread's address from the kept shell without waiting on the network" do
      expect(result["thread_offline"]).to include("answered" => true)
      expect(result["thread_offline"]["body"]).to include("the chat")
    end

    # A wall screen would otherwise sit on the browser's own error page until
    # somebody reloaded it.
    it "answers a hearth with nothing kept and no server with a page that keeps trying" do
      page = result["hearth_unreachable"]

      expect(page).to include("status" => 503)
      expect(page["type"]).to start_with("text/html")
      expect(page["body"]).to include("Can't reach the server", "location.reload()")
    end

    it "answers a connection that never responds with that page, rather than waiting forever" do
      expect(result["hanging_unkept"]).to include("answered" => true, "status" => 503)
      expect(result["hanging_unkept"]["body"]).to include("Can't reach the server")
    end

    # On a wall, the chat in place of the hearth looks like it's working.
    it "never opens a hearth it hasn't kept as the chat" do
      expect(result["unopened_hearth"]["body"]).not_to include("the chat")
      expect(result["unopened_hearth"]["status"]).to eq(503)
    end
  end

  describe "a deploy reload" do
    it "opens the new build, and opens it again with the internet gone" do
      expect(result["deploy_reload"]["body"]).to include("v2", "the kitchen hearth")
      expect(result["deploy_then_offline"]["body"]).to include("v2", "the kitchen hearth")
      expect(result["deploy_kept"]).to include("/assets/application-v2.js")
    end

    # The last working copy stays until a complete new one replaces it.
    it "keeps the build before when the new one's script doesn't come through" do
      expect(result["bad_reload"]["body"]).to include("v2")
      expect(result["bad_reload_then_offline"]["body"]).to include("v1", "the kitchen hearth")
      expect(result["bad_reload_kept"]).to include("/assets/application-v1.js")
      expect(result["bad_reload_kept"]).not_to include("/assets/application-v2.js")
    end

    it "opens the kept copy rather than the proxy's error page while the app is down" do
      expect(result["reload_server_down"]).to include("status" => 200)
      expect(result["reload_server_down"]["body"]).to include("the kitchen hearth")
    end

    # reload_preflight.js asks whether the SERVER has the page yet; the kept
    # copy would always say yes.
    it "leaves the reload's preflight to the network" do
      expect(result["preflight"]).to eq("handled" => false)
    end
  end

  it "carries a kept hearth across a worker update made offline" do
    expect(result["update_caches"].size).to eq(1)
    expect(result["update_caches"]).not_to include("familiar-v1")
    expect(result["update_then_offline"]["body"]).to include("the kitchen hearth")
  end

  describe "a page's data" do
    it "answers with the last good copy while the app is down or the connection hangs" do
      expect(result["data_server_down"]).to include("status" => 200, "body" => '{"timers":["pasta"]}')
      expect(result["data_hanging"]).to include("status" => 200, "body" => '{"timers":["pasta"]}')
    end
  end

  # Kept once it's opened, like a hearth, and never fetched on a phone that
  # doesn't show it.
  it "opens the kitchen tablet offline once it's been opened, without prewarming it" do
    expect(result["kitchen_prewarmed"]).to be(false)
    expect(result["kitchen_offline"]).to include("status" => 200)
    expect(result["kitchen_offline"]["body"]).to include("the kitchen tablet")
  end

  # Every shell opens from its kept copy, so a lapsed sign-in would otherwise never show.
  describe "a sign-in that lapsed" do
    it "tells the page, and opens the server's answer from then on", :aggregate_failures do
      expect(result["lapsed_first"]["body"]).to include("the chat")
      expect(result["lapsed_told"]).to be(true)
      expect(result["lapsed_next"]).to include("status" => 401)
      expect(result["lapsed_reopened"]).to eq(["https://familiar.ardesian.com/"])
    end

    it "still opens the kept copy with no connection, and the new one once signed in", :aggregate_failures do
      expect(result["lapsed_offline"]["body"]).to include("v1", "the chat")
      expect(result["signed_back_in"]["body"]).to include("v2")
      expect(result["signed_back_in_offline"]["body"]).to include("v2")
    end
  end
end
