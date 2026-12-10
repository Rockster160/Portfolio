require "rails_helper"

# What the Charts page draws for a readings payload, through the real
# Chart.js config in node.
RSpec.describe "the chart config for readings (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/chart_config_runner.js", symbolize: true) }

  it "rings a flagged dot in gold and keeps it on a line too dense for dots" do
    expect(result[:points]).to eq([
      { radius: 3, ring: "#3987e5" },
      { radius: 4, ring: result[:flag_color] },
      { radius: 0, ring: "#3987e5" },
    ])
  end

  it "draws the stretch held past the last report dashed and faint" do
    expect(result[:segments]).to eq([
      { dash: nil, color: nil },
      { dash: [4, 4], color: "rgba(57, 135, 229, 0.45)" },
    ])
  end

  it "leaves a series hidden from the legend out of the drawing" do
    expect(result[:labels]).to eq(["Mac battery", "Phone battery"])
    expect(result[:phone_hidden]).to be(true)
    expect(result[:bands_filled]).to eq(0)
  end
end
