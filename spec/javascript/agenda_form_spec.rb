require "rails_helper"

RSpec.describe "Agenda forms and wording (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/agenda_form_runner.js", symbolize: true) }

  it "says what's wrong before anything is sent" do
    expect(result[:problems]).to eq(
      fine:            nil,
      no_name:         "Give it a name",
      no_day:          "Pick a day",
      ends_first:      "It ends before it starts",
      ends_same_day:   "It ends before it starts",
      past_midnight:   nil,
      task:            nil,
      all_day:         nil,
      weekly:          nil,
      weekly_no_day:   "Pick at least one day",
      monthly_no_day:  "Pick at least one day",
      no_last_day:     "Pick the last day",
      last_day_before: "The last day is before it starts",
      no_count:        "Say how many times",
    )
  end

  it "says all of when something is" do
    expect(result[:when]).to eq(
      timed:     "Tue, Jan 5 · 6:00pm – 7:30pm",
      task:      "Tue, Jan 5 · 6:00pm",
      days_long: "Tue, Jan 5 · 9:00am – Thu, Jan 7 · 4:00pm",
      next_year: "Tue, Feb 1, 2028 · All day",
    )
  end

  it "says how a series repeats", :aggregate_failures do
    expect(result[:series][:weekly]).to eq("Every Tuesday, until Tue, Mar 2")
    expect(result[:series][:unnamed]).to include("5th")
    expect(result[:series][:unknown]).to eq("Repeats")
  end

  it "keeps a late night on the day it started and a trip on each of its days", :aggregate_failures do
    expect(result[:last_day]).to eq(trip: "2027-01-07", party: "2027-01-05")
    expect(result[:later]).to eq([nil, "All day", "until 4:00pm"])
  end

  it "puts an event on every day it covers", :aggregate_failures do
    expect(result[:on_day][:trip]).to eq(%w[2027-01-05 2027-01-06 2027-01-07])
    expect(result[:on_day][:party]).to eq(%w[2027-01-05])
    expect(result[:on_day][:all_day]).to eq(%w[2027-01-05 2027-01-06])
  end
end
