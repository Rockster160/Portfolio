require "rails_helper"

# The Agenda app reloads onto a new version, and the tablet app installs one, only while nobody
# is using it.
RSpec.describe "Agenda app updates" do
  let(:result) { JsRunner.output("spec/javascript/agenda_app_update_runner.js") }

  it "counts the app idle once it has gone untouched long enough", :aggregate_failures do
    expect(result["untouched"]).to be(true)
    expect(result["one_second_short"]).to be(false)
  end

  it "counts the app in use while something is open, typed or still saving", :aggregate_failures do
    expect(result["modal_open"]).to be(false)
    expect(result["typing"]).to be(false)
    expect(result["edit_waiting"]).to be(false)
  end

  it "reloads only when it's idle, online and nobody is in front of it", :aggregate_failures do
    expect(result["unattended"]).to eq("reload")
    expect(result["in_use"]).to eq("in-use")
    expect(result["offline"]).to eq("offline")
    expect(result["in_front"]).to eq("watching")
  end

  it "reloads a wall tablet in front of the room once it's idle", :aggregate_failures do
    expect(result["tablet_in_front"]).to eq("reload")
    expect(result["tablet_in_use"]).to eq("in-use")
  end

  # A phone runs nothing while the app is put away.
  it "reloads as someone opens or comes back to the app, before they touch it", :aggregate_failures do
    expect(result["just_opened"]).to eq("reload")
    expect(result["opened_offline"]).to eq("offline")
  end
end
