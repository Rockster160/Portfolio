require "rails_helper"

RSpec.describe TextSizeCss do
  def rewrite(css) = described_class.rewrite(css)

  it "ties pixel font sizes and line heights to Text size" do
    css = ".a{font-size:12px;line-height: 15px !important}"

    expect(rewrite(css)).to eq(
      ".a{font-size:calc(12px * var(--familiar-font-scale, 1));" \
      "line-height: calc(15px * var(--familiar-font-scale, 1)) !important}",
    )
  end

  it "scales the size in a font shorthand and keeps its line height" do
    expect(rewrite(".a { font: italic 700 12.5px/1 Georgia, serif; }")).to eq(
      ".a { font: italic 700 calc(12.5px * var(--familiar-font-scale, 1))/1 Georgia, serif; }",
    )
  end

  it "leaves sizes that are relative or already worked out alone" do
    css = <<~CSS
      .a { font-size: 0.85em; line-height: 1.2; }
      .b { font-size: calc(14px * var(--familiar-font-scale, 1)); }
      .c { font-size: clamp(24px, 95cqw, 56px); }
      .d { letter-spacing: 1px; max-font-size: 3px; }
      @media (max-width: 600px) { .e { width: 12px; } }
    CSS

    expect(rewrite(css)).to eq(css)
  end

  it "is the same on a second pass" do
    once = rewrite(".a { font-size: 12px; font: 13px/1.5 Menlo; }")

    expect(rewrite(once)).to eq(once)
  end
end
