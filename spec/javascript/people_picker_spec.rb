require "rails_helper"

RSpec.describe "People picker" do
  let(:open) { JsRunner.output("spec/javascript/people_picker_runner.js", symbolize: true) }

  it "keeps the names up until a press elsewhere is over, so nothing moves out from under it" do
    expect(open).to include(focused: true, pressing: true, letGo: true, afterPress: false)
  end

  it "puts the names away at once when the box is left without a press" do
    expect(open[:leftWithoutAPress]).to be(false)
  end

  it "puts the names away once someone is picked, and brings them back on a tap" do
    expect(open).to include(afterPicking: false, picked: ["Ana"], tappedAgain: true)
  end
end
