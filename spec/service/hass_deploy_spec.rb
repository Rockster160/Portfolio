require "rails_helper"

RSpec.describe HassDeploy do
  let(:user) { User.me }
  let(:base) { "http://hass.test:8123" }
  let(:headers) { { "Authorization" => "Bearer token", content_type: "application/json" } }

  def service(domain, service)
    stub_request(:post, "#{base}/api/services/#{domain}/#{service}")
  end

  before {
    allow(Dispel::Devices::Hass).to receive(:connection).with(user).and_return([base, headers])
    allow(described_class).to receive(:sleep)
  }

  it "pulls, then reloads the YAML" do
    reloads = %i[automation script scene].map { |domain| service(domain, :reload) }
    calls = [service(:shell_command, :git_pull), *reloads]
    calls.each { |call| call.to_return(status: 200, body: "[]") }

    described_class.call(user)

    expect(calls).to all(have_been_requested.once)
  end

  it "restarts instead, and waits for Home Assistant to answer again", :aggregate_failures do
    service(:shell_command, :git_pull).to_return(status: 200, body: "[]")
    restart = service(:homeassistant, :restart).to_return(status: 504)
    ping = stub_request(:get, "#{base}/api/")
    ping.to_return({ status: 502 }, { status: 200, body: "{}" })
    reload = service(:automation, :reload)

    described_class.call(user, restart: true)

    expect(restart).to have_been_requested.once
    expect(ping).to have_been_requested.twice
    expect(reload).not_to have_been_requested
  end

  it "says which step failed, and stops there" do
    service(:shell_command, :git_pull).to_return(status: 200, body: "[]")
    service(:automation, :reload).to_return(status: 500)
    script = service(:script, :reload)

    expect { described_class.call(user) }.to raise_error(
      described_class::Failed,
      "automation.reload answered 500",
    )
    expect(script).not_to have_been_requested
  end

  it "fails when Home Assistant never comes back from the restart" do
    service(:shell_command, :git_pull).to_return(status: 200, body: "[]")
    service(:homeassistant, :restart).to_return(status: 200, body: "[]")
    stub_request(:get, "#{base}/api/").to_timeout
    freeze_time
    allow(described_class).to receive(:sleep) { |seconds| travel(seconds.seconds) }

    expect { described_class.call(user, restart: true) }.to raise_error(
      described_class::Failed,
      /didn't come back/,
    )
  ensure
    travel_back
  end

  it "fails when the account has no Home Assistant" do
    allow(Dispel::Devices::Hass).to receive(:connection).with(user).and_return(nil)

    expect { described_class.call(user) }.to raise_error(described_class::Failed, /isn't set up/)
  end
end
