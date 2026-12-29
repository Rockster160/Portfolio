require "rails_helper"

RSpec.describe AgendaInk do
  steps = [0, 51, 102, 128, 153, 204, 255]
  colors = steps.product(steps, steps).map { |rgb| format("#%02X%02X%02X", *rgb) }

  it "gives text that reads on every calendar color, filled or tinted, on both themes" do
    unreadable = colors.flat_map { |color|
      palette = described_class.palette(color)
      palette.flat_map { |name, ink|
        theme = name.to_s[/\A(light|dark)/]&.to_sym
        shares = theme ? [0, 0.22, 0.32, 0.4] : [1]
        shares.filter_map { |share|
          behind = theme ? described_class.blend(color, described_class::PAGE[theme], share) : color
          [color, name, ink] if described_class.contrast(ink, behind) < 4.5
        }
      }
    }
    expect(unreadable).to be_empty
  end

  it "leaves a color alone where it already reads" do
    expect(described_class.palette("#000000")[:fill_going]).to eq(described_class::TONES[:going])
  end

  it "lists its colors in the order the page reads them back" do
    names = Rails.root.join("app/javascript/src/agenda_renderer/ink.js").read[/NAMES = \[(.*?)\]/m, 1].scan(/"(.+?)"/).flatten
    expect(names).to eq(described_class::NAMES.map { |name| name.to_s.dasherize })
    expect(described_class.for("#0160FF").split.length).to eq(names.length)
  end

  it "still answers for a calendar with no usable color" do
    expect(described_class.for(nil)).to eq(described_class.for("not a color"))
  end

  it "has page colors in the stylesheet that read on each theme's page and windows" do
    sheet = Rails.root.join("app/assets/stylesheets/config/agenda_ink.scss").read
    { light: ["#F3F7FF"], dark: ["#00102B", "#141A26"] }.each do |theme, surfaces|
      tones = sheet[/\$tones-on-#{theme}: \((.*?)\)/, 1].scan(/#\h{6}/)
      expect(tones.length).to eq(3)
      tones.product(surfaces).each { |tone, surface| expect(described_class.contrast(tone, surface)).to be >= 4.5 }
    end
  end

  it "keeps the calendar's quiet text readable on each page and on today's tint of the light one" do
    quiet = Rails.root.join("app/assets/stylesheets/pages/agenda.scss").read[/^\$agenda-quiet: ([\d.]+);/, 1].to_f
    [["#3C4F63", "#F3F7FF"], ["#3C4F63", "#DEEAFE"], ["#ECF0F1", "#00102B"]].each do |text, surface|
      shown = described_class.blend(text, surface, quiet)
      expect(described_class.contrast(shown, surface)).to be >= 4.5
    end
  end
end
