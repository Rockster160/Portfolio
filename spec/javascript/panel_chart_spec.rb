require "rails_helper"

# A chart a Jil task sends is in the phone widget's shape; a page draws it with
# the Charts page's Chart.js config. This drives the real conversion in node.
RSpec.describe "the panel chart conversion (JS-side)" do
  let(:cases) { JsRunner.output("spec/javascript/panel_chart_runner.js", symbolize: true) }

  it "lines every series up on the x values in the order they first appear" do
    sparse = cases[:sparse]

    expect(sparse[:labels]).to eq(["Mon", "Tue", "Wed"])
    expect(sparse[:datasets].pluck(:label)).to eq(["Price", "High"])
    expect(sparse[:datasets].pluck(:data)).to eq([[90, nil, nil], [140, 120, 110]])
  end

  it "keeps a series' own color and the shading between two of them" do
    sparse = cases[:sparse]

    expect(sparse[:datasets].last[:color]).to eq("#00ff00")
    expect(sparse[:datasets].first[:color]).to be_present
    expect(sparse[:areas]).to eq([{ low: "Price", high: "High", color: "#00ff00" }])
    expect(sparse[:chart_type]).to eq("line")
  end

  it "draws an unnamed series as bars from zero in the chart's color" do
    single = cases[:single]

    expect(single).to include(chart_type: "bar", zero_based: true, unit: "$", y_min: 0)
    expect(single[:datasets]).to eq([{ label: "Value", data: [3, 4], color: "#123456" }])
  end

  it "fills an area chart down to zero" do
    expect(cases[:area]).to include(chart_type: "line", zero_based: true)
  end

  it "reads a gauge or ring as the last value given, between 0 and 100 unless told" do
    expect(cases[:ring]).to eq(value: 75, fraction: 0.75)
    expect(cases[:gauge]).to eq(value: 150, fraction: 0.5)
    expect(cases[:over]).to eq(value: 250, fraction: 1)
    expect(cases[:blank]).to be_nil
  end
end
