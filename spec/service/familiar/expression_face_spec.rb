require "rails_helper"
require "chunky_png"

RSpec.describe Familiar::ExpressionState do
  before { allow(MonitorChannel).to receive(:broadcast_to) }

  # Pet state (theme + expression) now lives on the familiar-mode conversation,
  # not the user — so every case runs against a familiar conversation.
  def familiar_convo(user, theme)
    convo = user.conversations.create!(mode: :familiar)
    convo.update!(familiar_theme: theme)
    convo
  end

  it "accepts only faces the conversation's theme actually has" do
    byte = familiar_convo(User.me, "byte")
    moss = familiar_convo(create(:user), "moss")

    described_class.set(byte, "nerd")            # Byte has nerd
    expect(byte.reload.familiar_expression).to eq("nerd")

    described_class.set(byte, "grin")            # Byte has no grin → refused
    expect(byte.reload.familiar_expression).to eq("nerd")

    described_class.set(moss, "grin")            # Moss has grin
    expect(moss.reload.familiar_expression).to eq("grin")

    described_class.set(moss, "nerd")            # Moss has no nerd → refused
    expect(moss.reload.familiar_expression).to eq("grin")
  end

  it "shows 'thinking' as a transient overlay without persisting it as the mood" do
    convo = familiar_convo(create(:user), "byte")
    convo.update_column(:familiar_expression, "happy")

    # turn_started broadcasts a transient overlay but must NOT write the column
    # (the persistent mood stays put underneath the thinking face).
    described_class.transition!(convo, :turn_started)
    expect(convo.reload.familiar_expression).to eq("happy")
    expect(MonitorChannel).to have_received(:broadcast_to).with(
      convo.user, hash_including(data: hash_including(expression: "thinking", transient: true))
    )
  end

  it "keeps the mood put on settle — no drifting back to a default" do
    convo = familiar_convo(create(:user), "byte")
    convo.update_column(:familiar_expression, "nerd")

    # Every non-turn-start event just settles: re-broadcasts the STORED mood
    # (clearing any thinking overlay) without changing it. This is the fix for
    # "the face changed for a second then reverted".
    %i[turn_ended_clean proposals_awaiting proposals_executed proposals_cancelled talent_failed idle_long].each do |event|
      described_class.transition!(convo, event)
      expect(convo.reload.familiar_expression).to eq("nerd"), "#{event} moved the mood"
    end
  end

  it "waves only when the pet has the gesture art, and greets with thinking when it can't" do
    cobalt = familiar_convo(User.me, "cobalt")       # has face_wave.png
    suki   = familiar_convo(create(:user), "suki")   # has none

    described_class.wave!(cobalt)
    expect(MonitorChannel).to have_received(:broadcast_to).with(
      cobalt.user, hash_including(data: hash_including(expression: "wave", transient: true))
    )

    described_class.wave!(suki)   # no art → no wave broadcast at all
    expect(MonitorChannel).not_to have_received(:broadcast_to).with(
      suki.user, hash_including(data: hash_including(expression: "wave"))
    )

    described_class.greet!(cobalt)
    expect(MonitorChannel).to have_received(:broadcast_to).with(
      cobalt.user, hash_including(data: hash_including(expression: "wave", transient: true))
    ).twice

    described_class.greet!(suki)
    expect(MonitorChannel).to have_received(:broadcast_to).with(
      suki.user, hash_including(data: hash_including(expression: "thinking", transient: true))
    )
  end

  # The wave is a greeting gesture, not a mood — the sentiment picker must never
  # land on it, so it stays off the declared face set the picker draws from.
  it "keeps the wave gesture out of the selectable moods" do
    expect(Familiar::Faces.valid?(:cobalt, :wave)).to be(true)         # it has the art
    expect(Familiar::Faces.selectable(:cobalt)).not_to include(:wave)  # but it is not a mood
  end

  it "refuses `thinking` as a worn face — it is transitional, never a mood" do
    convo = familiar_convo(User.me, "byte")
    convo.update_column(:familiar_expression, "happy")

    described_class.wear(convo, "thinking")

    expect(convo.reload.familiar_expression).to eq("happy")   # unchanged — rejected
  end

  # Faces are driven entirely off the art on disk now: the hero paints the
  # resolved image for the current expression (FamiliarHelper#familiar_face_paths feeds
  # familiar/hero.js), with no per-theme list in the stylesheet to keep in step. So
  # the invariants are about the folder and the sentiment map, not CSS — and
  # they hold for every companion, including one added with no code touched.
  describe "the face art and the sentiment map" do
    # Every pet needs a neutral face (the resting default and resolver
    # fallback), a summary for each selectable face, and a thinking pose it has
    # art for, or the hero paints blank.
    it "gives every theme a neutral face, a thinking pose, and a summary for each face", :aggregate_failures do
      Familiar::Themes.all.each_key do |theme|
        expect(Familiar::Faces.valid?(theme, :neutral)).to be(true), "#{theme} has no neutral"
        expect(Familiar::Faces.valid?(theme, Familiar::Faces.thinking(theme))).to be(true), "#{theme} can't think"
        missing = Familiar::Faces.selectable(theme).reject { |f| Familiar::Faces.summary(f, theme) }
        expect(missing).to be_empty, "#{theme} has no summary for #{missing}"
      end
    end

    # A pet with no dedicated `thinking` art borrows a stand-in rather than its
    # resting face, so talking to it is a visible change. Byte DOES have the art,
    # so it keeps its own pose.
    it "borrows a thinking stand-in only when a pet lacks its own" do
      expect(Familiar::Faces.thinking(:byte)).to eq(:thinking)        # has face_thinking.png
      expect(Familiar::Faces.thinking(:gizmo)).not_to eq(:thinking)  # has none → stand-in
      expect(Familiar::Faces.thinking(:gizmo)).not_to eq(:neutral)   # and not its resting face
    end

    # Asking a pet for a face it was never drawn with lands on the nearest one it
    # has on the mood axes, never on nothing.
    it "resolves every face any pet knows to art each pet actually has" do
      Familiar::Themes.all.each_key do |theme|
        Familiar::Faces.known_names.each do |name|
          drawn = Familiar::Faces.resolve(theme, name)
          expect(Familiar::Faces.valid?(theme, drawn)).to be(true), "#{theme} #{name} → #{drawn}"
        end
      end
    end

    it "keeps a pet's own drawing and lands a missing face on the nearest by mood" do
      expect(Familiar::Faces.resolve(:bloom, :pounce)).to eq(:pounce)
      expect(Familiar::Faces.resolve(:kumoko, :hiding)).to eq(:hiding)
      expect(Familiar::Faces.resolve(:moss, :pounce)).not_to eq(:neutral)
      expect(Familiar::Faces.resolve(:bloom, :thinking)).to eq(:focused)
    end

    # The check-in is the one expression change with no model turn behind it: the
    # person taps how they're doing and the pet's face answers. The companions
    # drawn with a full set carry both halves of that directly; the ones with
    # holes fall back through the sentiment picker to their nearest face instead.
    it "every full-set companion can wear both check-in faces" do
      %w[byte moss glimmer suki kumoko mocha ghosty].each do |theme|
        %i[happy sad].each do |face|
          expect(Familiar::Faces.valid?(theme, face)).to be(true), "#{theme} cannot render #{face}"
        end
      end
    end
  end

  # Byte used to be drawn in two layers: a faceless `body.png` slime with the
  # eyes and mouth as a small transparent overlay on top. Every face is a
  # COMPLETE character now — slime, expression, bubbles, puddle, the lot — which
  # is what Moss, Suki and Glimmer always were, and the body layer is gone.
  #
  # Two things have to hold for a set drawn that way, and neither is visible in
  # a filename. A face that still carries only the eyes and mouth would render
  # as features floating on nothing; and a face placed anywhere but on the
  # others\' footprint makes the pet jump size and position as its mood changes.
  describe "Byte's full-character faces" do
    faces = Rails.root.glob("app/assets/images/familiar/byte/face_*.png")

    def alpha_rows(image)
      (0...image.height).select { |y|
        (0...image.width).any? { |x| ChunkyPNG::Color.a(image[x, y]) > 128 }
      }
    end

    it "draws a whole character in every one, not an overlay" do
      # Measured on a downsample — the question is 3% of the frame versus 30%,
      # and decoding half a million pixels a face to answer it is a waste. The
      # line sits well below a standing body because a pose can lower it
      # without making it an overlay: asleep and flattened, the whole slime
      # covers about a fifth.
      thin = faces.filter_map { |path|
        small = ChunkyPNG::Image.from_file(path).resample_nearest_neighbor(180, 180)
        cover = small.pixels.count { |px| ChunkyPNG::Color.a(px) > 128 } / (180.0 * 180)
        next if cover >= 0.12

        "#{path.basename} covers #{(cover * 100).round(1)}% of its frame"
      }

      expect(thin).to eq([]), "these look like the old eyes-and-mouth overlays:\n#{thin.join("\n")}"
    end

    it "stands every one on the same baseline" do
      # 555 on the 720 canvas, inherited from the `body.png` the first four were
      # aligned to. The number matters less than every face sharing it.
      off = faces.filter_map { |path|
        bottom = alpha_rows(ChunkyPNG::Image.from_file(path)).last
        next if (553..559).cover?(bottom)

        "#{path.basename} sits its puddle at y=#{bottom}"
      }

      expect(off).to eq([]), "these make the pet hop when the mood changes:\n#{off.join("\n")}"
    end
  end
end
