require "rails_helper"

# The wall calendar takes a new build, and the Agenda tablet app an update of
# itself, only while nobody is using the calendar.
RSpec.describe "Wall calendar idle" do
  let(:result) { JsRunner.output("spec/javascript/calendar_wall_runner.js") }

  it "is idle once it has gone untouched long enough" do
    expect(result["untouched"]).to be(true)
    expect(result["at_the_limit"]).to be(true)
  end

  it "is in use while it has been touched recently" do
    expect(result["just_touched"]).to be(false)
    expect(result["one_second_short"]).to be(false)
  end

  it "is in use while something is open over it, however long ago it was touched" do
    expect(result["modal_open"]).to be(false)
  end

  it "is in use while an edit is still on its way to the server" do
    expect(result["edit_waiting"]).to be(false)
  end
end
