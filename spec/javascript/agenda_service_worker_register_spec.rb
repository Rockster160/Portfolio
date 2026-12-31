require "rails_helper"

# The agenda page asks the browser to check for a newer worker on every load.
# That check is a fetch, and it fails whenever the network drops or a deploy is
# swapping servers; the next page load checks again, so a failure is nothing to
# report.
RSpec.describe "Agenda service worker registration" do
  let(:result) { JsRunner.output("spec/javascript/agenda_service_worker_register_runner.js") }

  it "checks for a newer worker, and lets a failed check go without an error" do
    expect(result["updates"]).to eq(1)
    expect(result["unhandled"]).to be_empty
  end
end
