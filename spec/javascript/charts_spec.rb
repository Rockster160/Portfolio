require "rails_helper"

# Charts in the browser, through the real modules in node: the Chart.js config
# the Charts page draws a readings payload with, and the conversion that lets a
# page draw a chart a spell sent in the phone widget's shape.
RSpec.describe "Charts (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/charts_runner.js", symbolize: true) }

  describe "the Chart.js config for readings" do
    let(:config) { result[:config] }

    it "rings a flagged dot in gold and keeps it on a line too dense for dots" do
      expect(config[:points]).to eq([
        { radius: 3, ring: "#3987e5" },
        { radius: 4, ring: config[:flag_color] },
        { radius: 0, ring: "#3987e5" },
      ])
    end

    it "draws the stretch held past the last report dashed and faint" do
      expect(config[:segments]).to eq([
        { dash: nil, color: nil },
        { dash: [4, 4], color: "rgba(57, 135, 229, 0.45)" },
      ])
    end

    it "leaves a series hidden from the legend out of the drawing" do
      expect(config[:labels]).to eq(["Mac battery", "Phone battery"])
      expect(config[:phone_hidden]).to be(true)
      expect(config[:bands_filled]).to eq(0)
    end
  end

  describe "a widget chart on a page" do
    let(:panel) { result[:panel] }

    it "lines every series up on the x values in the order they first appear" do
      sparse = panel[:sparse]

      expect(sparse[:labels]).to eq(["Mon", "Tue", "Wed"])
      expect(sparse[:datasets].pluck(:label)).to eq(["Price", "High"])
      expect(sparse[:datasets].pluck(:data)).to eq([[90, nil, nil], [140, 120, 110]])
    end

    it "keeps a series' own color and the shading between two of them" do
      sparse = panel[:sparse]

      expect(sparse[:datasets].last[:color]).to eq("#00ff00")
      expect(sparse[:datasets].first[:color]).to be_present
      expect(sparse[:areas]).to eq([{ low: "Price", high: "High", color: "#00ff00" }])
      expect(sparse[:chart_type]).to eq("line")
    end

    it "draws an unnamed series as bars from zero in the chart's color, and fills an area to zero" do
      expect(panel[:single]).to include(chart_type: "bar", zero_based: true, unit: "$", y_min: 0)
      expect(panel[:single][:datasets]).to eq([{ label: "Value", data: [3, 4], color: "#123456" }])
      expect(panel[:area]).to include(chart_type: "line", zero_based: true)
    end

    it "reads a gauge or ring as the last value given, between 0 and 100 unless told" do
      expect(panel[:ring]).to eq(value: 75, fraction: 0.75)
      expect(panel[:gauge]).to eq(value: 150, fraction: 0.5)
      expect(panel[:over]).to eq(value: 250, fraction: 1)
      expect(panel[:blank]).to be_nil
    end
  end
end
