require "rails_helper"

RSpec.describe "Installs a change is waiting on", type: :request do
  let(:user) { User.me }
  let!(:list) { create(:list, name: "Claude", user: user) }
  let(:api_key) { ApiKey.create!(user: user, name: "Laptop") }
  let!(:phone) { AppDevice.issue!(user, name: "iPhone", platform: :ios) }
  let!(:ipad) { AppDevice.issue!(user, name: "iPad", platform: :ipados) }
  let!(:mac) { AppDevice.issue!(user, name: "Roccos MBP", platform: :macos) }

  def items = list.list_items.reload.pluck(:name)

  def needs(*devices, app: :familiar)
    post "/api/v1/app_installs", params: { app: app, devices: devices },
      headers: { "Authorization" => "Bearer #{api_key.key}" }
  end

  def opened(issued, built_at)
    patch "/api/ios/device", params: { built_at: built_at.iso8601 },
      headers: { "Authorization" => "Bearer #{issued.last}" }
  end

  def watch_opened(built_at)
    post "/api/ios/builds", params: { device: :watch, built_at: built_at.iso8601 },
      headers: { "Authorization" => "Bearer #{phone.last}" }
  end

  before { allow(AppDevicePushWorker).to receive(:perform_async) }

  it "lists only the devices a change names", :aggregate_failures do
    needs("mac")
    expect(response).to have_http_status(:ok)
    expect(items).to contain_exactly("Install Familiar on Mac")

    needs("watch")
    expect(items).to contain_exactly("Install Familiar on Mac", "Install Familiar on Watch")
  end

  it "lists every device the app is on for `all`" do
    needs("all")

    expect(items).to contain_exactly(
      "Install Familiar on iPhone",
      "Install Familiar on iPad",
      "Install Familiar on Mac",
      "Install Familiar on Watch",
    )
  end

  it "clears a device once it opens a build made after the change", :aggregate_failures do
    needs("mac", "iphone")

    opened(mac, 1.hour.ago)
    expect(items).to contain_exactly("Install Familiar on Mac", "Install Familiar on iPhone")

    opened(mac, 1.minute.from_now)
    expect(items).to contain_exactly("Install Familiar on iPhone")

    opened(ipad, 1.minute.from_now)
    expect(items).to contain_exactly("Install Familiar on iPhone")
  end

  it "waits again on a device the next change names, even one already installed" do
    needs("mac")
    opened(mac, 1.minute.from_now)
    travel 2.minutes
    needs("mac")
    opened(mac, 1.minute.ago)

    expect(items).to contain_exactly("Install Familiar on Mac")
  end

  it "clears the watch when it opens a newer build", :aggregate_failures do
    needs("watch", "iphone")

    watch_opened(1.minute.from_now)
    expect(response).to have_http_status(:ok)
    expect(items).to contain_exactly("Install Familiar on iPhone")
  end

  it "keeps each app's installs to its own", :aggregate_failures do
    lists_phone = AppDevice.issue!(user, name: "iPhone", app: "lists", platform: :ios)
    needs("iphone", app: :lists)
    needs("iphone")

    opened(lists_phone, 1.minute.from_now)
    expect(items).to contain_exactly("Install Familiar on iPhone")
  end

  it "refuses a device the app isn't installed on, and a change naming none", :aggregate_failures do
    needs("watch", app: :lists)
    expect(response).to have_http_status(:unprocessable_entity)

    needs
    expect(response).to have_http_status(:unprocessable_entity)
    expect(items).to be_empty
  end

  describe "an app's install link" do
    def give_link(key, app: :agenda, url: "https://testflight.apple.com/join/Cal123")
      patch "/api/v1/app_installs/link", params: { app: app, url: url },
        headers: { "Authorization" => "Bearer #{key.key}" }
    end

    it "keeps the link the TestFlight script sends, apart from Familiar's" do
      AppDevice.install_url = "https://testflight.apple.com/join/Fam456"

      give_link(api_key)

      expect(response).to have_http_status(:ok)
      expect(AppDevice.install_url(:agenda)).to eq("https://testflight.apple.com/join/Cal123")
      expect(AppDevice.install_url).to eq("https://testflight.apple.com/join/Fam456")
    end

    it "takes it only from an admin" do
      give_link(ApiKey.create!(user: create(:user), name: "Theirs"))

      expect(response).to have_http_status(:forbidden)
      expect(AppDevice.install_url(:agenda)).to be_nil
    end
  end

  describe "when an app's TestFlight build ends" do
    let(:ends) { Time.zone.parse("2027-03-21 13:02") }

    def report(fields)
      patch "/api/v1/app_installs/expiry", params: { app: :agenda, **fields },
        headers: { "Authorization" => "Bearer #{api_key.key}" }
    end

    # What the scheduled warning does when its time comes.
    def warn_for(expires_at)
      BuildExpiryWorker.new.perform(user.id, "agenda", expires_at.iso8601)
    end

    before { allow(BuildExpiryWorker).to receive(:perform_at) }

    it "warns two weeks before, and a newer build takes the warning back", :aggregate_failures do
      report(expires_at: ends.iso8601)

      expect(response).to have_http_status(:ok)
      expect(BuildExpiryWorker).to have_received(:perform_at)
        .with(ends - 14.days, user.id, "agenda", ends.iso8601)
      expect(items).to be_empty

      warn_for(ends)
      expect(items).to eq(["New Agenda build: TestFlight's ends Mar 21"])

      report(expires_at: (ends + 30.days).iso8601)
      expect(items).to be_empty

      warn_for(ends)
      expect(items).to be_empty
    end

    it "takes the warning back once the App Store has it" do
      report(expires_at: ends.iso8601)
      warn_for(ends)

      report(released: true)

      expect(items).to be_empty
      expect(AppDevices::BuildExpiry.new(user, :agenda).current).to be_nil
    end
  end
end
