require "rails_helper"

# Quick add closes with a stray tap, so what's typed stays until it has been added.
RSpec.describe "Agenda quick add (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/agenda_quick_add_runner.js", symbolize: true) }

  it "keeps what was typed when it's closed and opened again, ready to add" do
    expect(result).to include(reopened: "Dinner tomorrow at 6pm", can_add: true, added: "")
  end

  it "keeps it while it's in the full form, until that form adds it" do
    expect(result).to include(handed_over: "Lunch tomorrow at noon", added_there: "")
  end
end
