require "rails_helper"

# `--familiar-font-scale` is applied in ONE place — `font-size` on `.familiar-msg` —
# and everything inside a bubble must inherit it or be a percentage of it. A
# plain px size anywhere in a bubble opts that element out of the scale.
# Asserted against the COMPILED cascade, since it is a property of the whole
# sheet rather than of any one rule.
RSpec.describe "Familiar thread font scaling" do
  # The parts of a message bubble a reader reads. The pet's own chrome (hero,
  # drawer, kiosk pad, header) is deliberately not in scope, and neither is the
  # composer: iOS Safari zooms the whole layout viewport for a focused field
  # under 16px, so that one has a hard floor and can't ride a scale below 100.
  in_bubble = /
    familiar-msg-kind-familiar_activity | familiar-msg-kind-action_chip |
    familiar-msg-action- | familiar-msg-manage- | familiar-msg-meta | familiar-msg-peer |
    familiar-msg-activity-detail | multi-select-submit
  /x

  # Terminal output has its own sizing for its own reasons, and a non-owner —
  # which is everyone this preference was built for — never sees one.
  terminal = /kind-claude|kind-shell/

  # A ✕ centered in a fixed 26px square doesn't get to grow.
  fixed_box = /is-remove/

  # The surfaces most likely to be re-added with a hard size, each named so a
  # failure says WHICH one went back rather than only that something did.
  named = {
    ".familiar-msg.familiar-msg-kind-familiar_activity [data-body]" => "the ✓ receipt for a talent that ran",
    ".familiar-msg.familiar-msg-kind-action_chip [data-body]"       => "the chip for a quick-action tap",
    ".familiar-msg-action-row"                                      => "a talent row waiting to be checked",
    ".familiar-msg .familiar-msg-meta"                              => "the timestamp under a message",
  }

  let(:rules) { CompiledCss.sized }

  it "sizes everything in a bubble relative to the one scaled anchor" do
    offenders = rules.select { |r|
      r["selector"].match?(in_bubble) &&
        !r["selector"].match?(terminal) &&
        !r["selector"].match?(fixed_box) &&
        r["font_size"].match?(/\A[\d.]+px\z/)
    }

    expect(offenders.map { |r| "#{r["selector"]} { font-size: #{r["font_size"]} }" }).to eq([])
  end

  # The anchor and the four surfaces hanging off it, in one example: they are
  # one fact — the multiplication happens once and everything under it is a
  # percentage — and splitting them into five cost five compiles of the sheet
  # to assert five halves of the same sentence. The failure still names the
  # surface, which is the only thing the split was buying.
  it "multiplies the anchor by the reader's scale, and sizes each surface off it" do
    expect(rules.find { |r| r["selector"] == ".familiar-msg" }&.fetch("font_size")).to match(
      /\Acalc\(14px \* var\(--familiar-font-scale/,
    )

    broken = named.filter_map { |selector, what|
      size = rules.find { |r| r["selector"] == selector }&.fetch("font_size")
      next if size&.match?(/\A[\d.]+%\z/)

      "#{what} (#{selector}): #{size || "no longer sets a font-size"}"
    }

    expect(broken).to eq([])
  end
end
