require "rails_helper"

# Fleet telemetry sends one field per record, so the bridge's forwarding
# allowlist decides which requested fields can reach Rails at all: a field
# requested but not forwarded is dropped as noise and its cached value freezes.
RSpec.describe TeslaService do
  # The bridge tails a feed file at load, so it can't be required — read the
  # constant out of the source instead.
  def bridge_fields
    source = ::Rails.root.join("bin/tesla_telemetry_bridge.rb").read
    body = source[/^VEHICLE_FIELDS = %w\[(.*?)\]/m, 1]
    body.to_s.split.map(&:to_sym)
  end

  it "forwards every field TeslaService requests" do
    expect(bridge_fields).to match_array(::TeslaService.fields(nil).keys)
  end
end
