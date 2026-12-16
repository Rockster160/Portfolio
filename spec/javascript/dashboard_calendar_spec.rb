require "rails_helper"

# The dashboard's Calendar cell lists events under their days. An event already
# under way when today began is listed under today, and a day with nothing on it
# still gets its date line.
RSpec.describe "dashboard calendar cell (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/dashboard_calendar_runner.js") }
  let(:days) { result["days"] }

  it "lists ongoing events under today, all-day first, and keeps every day in order" do
    expect(result["lines"]).to eq([
      "CLOCK",
      days[0],
      "★ PTO",
      "★ Gotcha",
      "• Overnight",
      "10:00pm-11:59pm",
      "",
      days[1],
      days[2],
      "• Lunch",
      "12:00pm-1:00pm",
      "",
      days[3],
      days[4],
      "★ Trip",
    ])
  end
end
