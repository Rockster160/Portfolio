require "rails_helper"

# A thread is only marked read from a window someone could be reading, since
# marking it read takes its notifications off every other device.
RSpec.describe "Familiar looking check" do
  let(:result) { JsRunner.output("spec/javascript/familiar_looking_runner.js") }

  it "doesn't count a browser window behind other windows" do
    expect(result["browser_focused"]).to be(true)
    expect(result["browser_behind"]).to be(false)
  end

  it "checks again when the browser window comes back to the front" do
    expect(result["browser_focus_calls_back"]).to eq(1)
  end

  it "takes the app's word for whether it's in front" do
    expect(result["app_never_said"]).to be(true)
    expect(result["app_behind"]).to be(false)
    expect(result["app_front"]).to be(true)
  end

  it "checks again only when the app comes back to the front" do
    expect(result["app_behind_calls_back"]).to eq(1)
    expect(result["app_front_calls_back"]).to eq(2)
  end

  it "doesn't count a hidden page" do
    expect(result["app_hidden"]).to be(false)
  end
end
