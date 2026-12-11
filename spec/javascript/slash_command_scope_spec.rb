require "rails_helper"

# The slash popover used to offer all 21 commands in every thread, so a Familiar
# conversation advertised eight ways to manage a Claude session and a shell it
# can't reach, and a non-owner was offered `/mode` in a thread that's pinned to
# familiar. None of them would have worked - FamiliarController and MessageIntake
# refuse each one - but a menu full of dead entries is its own bug.
#
# This runs the real module rather than re-deriving the list, so a command added
# without a `modes:` key fails here instead of quietly showing up everywhere.
RSpec.describe "Slash command scoping" do
  let(:mac_only) { %w[sessions switch adopt join new watch unwatch watches wait waits abort pwd help] }

  # Four threads is the whole matrix, so they're all asked for at once rather
  # than a node process per example — the examples below differ in what they
  # claim about the answer, not in what they need computed.
  threads = [[:familiar, true], [:claude, true], [:familiar, false], [:speak, true]]

  let(:menus) {
    script = <<~JS
      import { available } from "#{Rails.root.join("app/javascript/src/pages/familiar/slash_commands.js")}";
      const threads = #{threads.map { |mode, owner| [mode.to_s, owner] }.to_json};
      console.log(JSON.stringify(threads.map(([mode, owner]) => available({ mode, owner }).map((c) => c.name))));
    JS
    threads.zip(JsRunner.eval_module(script)).to_h
  }

  def offered(mode:, owner:)
    menus.fetch([mode, owner])
  end

  describe "a Familiar thread" do
    it "offers nothing that lives on the Mac" do
      expect(offered(mode: :familiar, owner: true)).not_to include(*mac_only)
    end

    it "keeps the Familiar commands and the ones that work in any thread" do
      expect(offered(mode: :familiar, owner: true)).to include(
        "familiar", "today", "reset", "rename", "archive", "fork", "clear"
      )
    end
  end

  describe "a Claude thread" do
    it "still offers the whole Mac surface" do
      expect(offered(mode: :claude, owner: true)).to include(*mac_only)
    end

    it "leaves out the Familiar-only ones" do
      expect(offered(mode: :claude, owner: true)).not_to include("familiar", "reset", "compact")
    end
  end

  # Non-owners are pinned to familiar mode (FamiliarController#familiar_only?), so mode is
  # the only command that's theirs to lose - everything else in a Familiar thread
  # acts on their own conversation.
  describe "a non-owner" do
    it "isn't offered a mode switch they can't make" do
      expect(offered(mode: :familiar, owner: false)).not_to include("mode")
      expect(offered(mode: :familiar, owner: true)).to include("mode")
    end

    it "keeps everything else about their own thread" do
      expect(offered(mode: :familiar, owner: false)).to include("familiar", "reset", "rename", "archive")
    end
  end

  it "gives every command a home, so a new one can't default to showing everywhere" do
    # `/speak` and its `/j` alias are deliberately homeless: the bare-dot aside
    # is Familiar-only, because a terminal is full of leading dots, so these are
    # how a command reaches Incantation from anywhere else.
    everywhere = %w[rename archive fork clear mode speak j]
    scoped     = offered(mode: :claude, owner: true) | offered(mode: :familiar, owner: true)
    speak = offered(mode: :speak, owner: true)

    # A speak thread reaches neither the Mac's meta handler nor Familiar, so what
    # it offers is exactly the always-available set.
    expect(speak).to match_array(everywhere)
    expect(scoped).to include(*everywhere)
  end
end
