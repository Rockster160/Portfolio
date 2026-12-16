require "rails_helper"

# The status line above a Claude thread, the Familiar app's version of the CLI's.
RSpec.describe "Claude thread status line (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/claude_status_runner.js") }

  it "reads like the CLI's status line: model, context in use, then plan usage" do
    expect(result["mini"]).to eq("Opus 5.5 · 23% ctx · 5h 41% · wk 13%")
  end

  # Claude threads run on the Mini unless one was opened on the laptop, so only
  # the exception is worth the words.
  it "names the laptop when the thread runs there" do
    expect(result["laptop"]).to eq("laptop · Opus 5.5 · 23% ctx · 5h 41% · wk 13%")
  end

  it "leaves out a figure the Mac never reported rather than showing it as 0%" do
    expect(result["no_plan"]).to eq("Opus 5.5 · 4% ctx")
    expect(result["never_run"]).to eq("laptop")
  end

  it "says nothing on a thread that isn't Claude" do
    expect(result["shell_thread"]).to eq("")
  end
end
