require "rails_helper"

# The chat keeps the open thread in its address, so a reload of it on a weak
# signal has to open from the phone's copy straight away rather than wait on a
# network that may never answer.
RSpec.describe "Familiar worker with a thread in the address and no network" do
  let(:result) { JsRunner.output("spec/javascript/familiar_worker_conversation_runner.js") }

  it "answers from the cached shell without waiting" do
    expect(result["answered"]).to be(true)
    expect(result["body"]).to include("cached shell")
  end
end
