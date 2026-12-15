require "rails_helper"

# Properties of the compiled Familiar stylesheet (pages/familiar.scss) that only
# exist in the whole cascade, rather than in any one rule: which @media a rule
# sits under, which of two rules wins, what every rule in a region sets.
# CompiledCss compiles it once for the suite.
RSpec.describe "Familiar stylesheet" do
  # `--familiar-font-scale` is applied in ONE place, `font-size` on
  # `.familiar-msg`, and everything in a bubble inherits it or is a percentage
  # of it. A plain px size anywhere in a bubble opts that element out.
  describe "thread font scaling" do
    # The parts of a bubble a reader reads. The pet's own chrome (hero, drawer,
    # kiosk pad, header) is not in scope, and neither is the composer: iOS Safari
    # zooms the layout for a focused field under 16px, so it has a hard floor.
    in_bubble = /
      familiar-msg-kind-familiar_activity | familiar-msg-kind-action_chip |
      familiar-msg-action- | familiar-msg-manage- | familiar-msg-meta | familiar-msg-peer |
      familiar-msg-activity-detail | multi-select-submit
    /x

    # Terminal output has its own sizing, and a non-owner never sees one.
    terminal = /kind-claude|kind-shell/

    # A ✕ centered in a fixed 26px square doesn't get to grow.
    fixed_box = /is-remove/

    # Each named, so a failure says which one went back to a hard size.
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

  # The compact hero row (character and chips side by side) is for a short
  # window or an on-screen keyboard. Composer focus, the keyboard trigger, also
  # comes from a mouse click, so it is gated to coarse pointers.
  describe "the compact hero" do
    let(:triggers) {
      CompiledCss.rules.select { |r|
        r["selector"].include?(".familiar-hero") && r["body"].include?("flex-direction: row")
      }
    }

    # The kiosk is a fixed half/half split the compact row would swap the
    # character out of.
    it "never collapses the hero unconditionally, and never on the kiosk wall" do
      expect(triggers.select { |t| t["conditions"].empty? }.pluck("selector")).to eq([])
      expect(triggers.pluck("selector")).to all(include('not([data-kiosk="true"])'))
    end

    it "makes room for a keyboard only where there is one, and still collapses a short window" do
      focus_rule = triggers.find { |t| t["selector"].match?(/data-familiar-input\]:focus/) }
      short_rule = triggers.find { |t| t["selector"].match?(/data-active-mode="familiar"/) }

      expect(focus_rule).not_to be_nil, "the keyboard-up trigger is gone entirely"
      expect(focus_rule["conditions"]).to include("@media (pointer: coarse)")
      expect(short_rule).not_to be_nil, "the short-window trigger is gone entirely"
      expect(short_rule["conditions"]).to eq(["@media (max-height: 560px)"])
    end
  end

  # An <img> with no dimensions is 0px tall until its bytes land, so a picture
  # in the thread gets a frame reserved up front, the same height empty as full.
  describe "the thread image frame" do
    let(:rules) { CompiledCss.rules.select { |r| r["selector"].include?(".familiar-attachment-image") } }
    let(:frame) {
      rules.find { |r|
        r["selector"].end_with?(".familiar-attachment-image") && r["selector"].exclude?("loaded")
      }
    }

    it "reserves a real box, and the picture arriving never changes its height" do
      expect(frame).not_to be_nil, "the image frame rule is gone entirely"
      expect(frame["body"]).to match(/height: \d+px/)
      expect(frame["body"]).to match(/width: \d+px/)

      loaded = rules.select { |r| r["selector"].include?("familiar-attachment-loaded") }
      expect(loaded).not_to be_empty, "nothing marks the frame as loaded"

      offenders = loaded.select { |r| r["body"].match?(/(^|[; ])(height|max-height|aspect-ratio|padding):/) }
      expect(offenders.pluck("selector")).to eq([])
    end

    # A fixed height holds for every shape of picture only because the picture
    # is fitted inside it: `cover` would crop and a plain stretch would squash.
    it "fits the picture inside the frame rather than cropping it" do
      img = rules.find { |r| r["selector"].match?(/\.familiar-attachment-image img\z/) }

      expect(img).not_to be_nil
      expect(img["body"]).to include("object-fit: contain")
      expect(img["body"]).to match(/height: 100%/)
    end

    # Pulsing a loaded frame would pulse the picture, and turning motion down
    # must not take the reserved height with it.
    it "stops the waiting animation once loaded, and for anyone who asked for less motion" do
      loaded = rules.find { |r| r["selector"].end_with?(".familiar-attachment-loaded") }
      still  = rules.find { |r| r["conditions"].include?("@media (prefers-reduced-motion: reduce)") }

      expect(frame["body"]).to match(/animation: familiar-attachment-wait/)
      expect(loaded["body"]).to include("animation: none")
      expect(still).not_to be_nil, "the frame breathes even when motion is turned down"
      expect(still["body"]).to include("animation: none")
      expect(still["body"]).not_to match(/height/)
    end
  end

  # Badges hang `position: absolute` off `position: relative` header buttons. A
  # press reset that set `position` on `button:active` would outrank the anchor,
  # and the badge would resolve against the whole app the moment it is touched.
  describe "pressed-button anchors" do
    # Each anchor, and every class above it.
    anchors = {
      "the unread count on the hamburger"     => {
        own:       "familiar-drawer-toggle",
        ancestors: %w[ctr-familiar familiar-app familiar-header],
      },
      "the update badge on the reload button" => {
        own:       "familiar-reload-btn",
        ancestors: %w[ctr-familiar familiar-app familiar-header],
      },
    }

    # The class bucket counts pseudo-classes and attribute selectors, which is
    # why `:active` outranks a rule with the same number of classes.
    def specificity(selector)
      bare = selector.gsub(/::[a-z-]+/, "")

      [
        bare.scan(/#[\w-]+/).length,
        bare.scan(/\.[\w-]+/).length + bare.scan(/:[a-z-]+(\([^)]*\))?/).length +
          bare.scan(/\[[^\]]*\]/).length,
        bare.scan(/(?:\A|[\s>+~])([a-z][\w-]*)/).length,
      ]
    end

    # Does this selector apply to that anchor, pressed? Every class it names
    # has to be on the element or above it, and its last compound has to land
    # on the button itself, which keeps the badge's own rule out of the answer.
    def applies?(selector, anchor)
      return false if selector.include?("::")

      known = anchor[:ancestors] + [anchor[:own]]
      return false unless selector.scan(/\.([\w-]+)/).flatten.all? { |c| known.include?(c) }
      return false unless selector.scan(/:([a-z-]+)/).flatten.all? { |p| p == "active" }

      final = selector.split(/[\s>+~]+/).last
      return false unless final.scan(/\.([\w-]+)/).flatten.all? { |c| c == anchor[:own] }

      final.scan(/(?:\A|[\s>+~])([a-z][\w-]*)/).flatten.all? { |tag| tag == "button" }
    end

    # Every `position` the anchor could take while pressed, in cascade order:
    # specificity, then document order. The last one is what the browser paints.
    def positions_for(anchor)
      CompiledCss.rules.each_with_index.flat_map { |rule, index|
        value = rule["body"][/(?:\A|[;{]\s*)position:\s*([^;]+)/, 1]
        next [] if value.nil? || rule["conditions"].present?

        rule["selector"].split(",").map(&:strip).filter_map { |selector|
          next unless applies?(selector, anchor)

          { selector: selector, value: value.strip, order: [specificity(selector), index] }
        }
      }.sort_by { |hit| hit[:order] }
    end

    anchors.each do |what, anchor|
      it "keeps #{what} a containing block while it is being pressed" do
        winner = positions_for(anchor).last

        expect(winner).not_to be_nil, "nothing positions .#{anchor[:own]} at all"
        expect(winner[:value]).not_to eq("static"),
          "`#{winner[:selector]}` wins and drops .#{anchor[:own]} out of position"
      end
    end

    # The press nudge is a `translate`, which moves only the paint, and the
    # reset cancels exactly that. One that set `top` or `position` would make a
    # fixed button jump under the finger, and the release would miss.
    it "nudges and cancels a press without touching any button's positioning" do
      reset = CompiledCss.rules.find { |rule|
        rule["selector"].split(",").map(&:strip).include?(".ctr-familiar .familiar-app button:active")
      }

      expect(reset).not_to be_nil, "the app-wide press reset is gone entirely"
      expect(reset["body"].scan(/([a-z-]+):/).flatten).to eq(["translate"])

      forms = Rails.root.join("app/assets/stylesheets/components/forms.scss").read
      nudge = forms[/&:active \{[^}]*translate[^}]*\}/]
      expect(nudge).to be_present, "the app-wide press nudge isn't a translate"
      expect(nudge).not_to match(/\b(?:top|position):/)
    end
  end
end
