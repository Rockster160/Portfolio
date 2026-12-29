require "rails_helper"

# What the Agenda asks for as it opens and is come back to, and whose calendar it draws.
RSpec.describe "AgendaSync (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/agenda_sync_runner.js", symbolize: true) }

  # A delta can't name what was deleted, so past a few minutes, on a new day, or with a different
  # set of calendars, the whole calendar is asked for again.
  describe "coming back" do
    let(:returns) { result[:returns] }

    it "asks only for what changed after a moment away" do
      expect(returns[:soon][:asked]).to eq(["delta"])
    end

    it "drops an event deleted elsewhere after longer, on a new day, and with a new calendar", :aggregate_failures do
      expect(returns[:later]).to eq({ asked: ["bootstrap"], names: ["Dinner"] })
      expect(returns[:next_day]).to eq({ asked: ["delta", "bootstrap"], names: ["Dinner"] })
      expect(returns[:new_calendar]).to eq({ asked: ["delta", "bootstrap"], names: ["Dinner"] })
    end

    it "tries again after a launch with no connection" do
      expect(result[:failed_launch]).to eq({ offline: ["Dinner"], back: ["Lunch"] })
    end
  end

  describe "someone else signing in" do
    let(:person) { result[:another_person] }

    it "starts over without sending the first person's changes", :aggregate_failures do
      expect(person).to include(reloaded: 1, sent: [])
      expect(person[:second]).to eq({ names: ["Theirs"], waiting: 0, reloaded: 0 })
    end

    it "draws nobody's calendar until it knows whose it is, and brings the first person's changes back", :aggregate_failures do
      expect(person[:before_sure]).to eq([])
      expect(person[:back]).to eq({ names: ["Private", "Unsent"], waiting: 1 })
    end
  end

  it "sends waiting changes from the site's other pages only for the person signed in", :aggregate_failures do
    expect(result[:elsewhere_same]).to eq(["POST /agenda_items"])
    expect(result[:elsewhere_other]).to eq([])
  end

  it "takes a refused event off the calendar with the files loaded as the bundle loads them" do
    expect(result[:refused]).to eq([])
  end
end
