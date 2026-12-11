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
end
