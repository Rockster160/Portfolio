require "rails_helper"

# How big the thread's text renders, per device.
#
# Stored on the user rather than in localStorage because Familiar can change it
# too ("make the text bigger"), and a preference that only exists in one
# browser is not reachable from a talent.
RSpec.describe "Familiar text size" do
  let(:user)   { create(:user) }
  let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar", last_message_at: Time.current) }
  let(:msg)    { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  def run(payload)
    markers = [{ talent_name: :set_font_size, payload: payload, span: [0, 0] }]
    Familiar::ProposalBuilder.create(user: user, message: msg, markers: markers)
  end

  describe User do
    # Clamped rather than validated: it's written from a stepper and from a
    # talent, and neither is a place to raise.
    it "clamps rather than rejecting" do
      user.update!(familiar_font_scale: 500)
      expect(user.reload.familiar_font_scale).to eq(User::FONT_SCALE_RANGE.max)

      user.update!(familiar_font_scale: 10)
      expect(user.reload.familiar_font_scale).to eq(User::FONT_SCALE_RANGE.min)
    end

    it "defaults to the design size and survives another preference beside it" do
      expect(user.familiar_font_scale).to eq(100)

      user.update!(familiar_font_scale: 120)
      user.update!(familiar_prefs: user.familiar_prefs.merge("something_else" => true))

      expect(user.reload.familiar_font_scale).to eq(120)
    end
  end

  describe "set_font_size" do
    it "steps, resets, or takes an outright percentage", :aggregate_failures do
      [
        [100, { direction: :bigger }, 100 + User::FONT_SCALE_STEP],
        [120, { direction: :smaller }, 120 - User::FONT_SCALE_STEP],
        [170, { direction: :reset }, 100],
        [100, { percent: 150 }, 150],
        [70, { direction: :smaller }, 60],
        [100, { percent: 60 }, 60],
      ].each do |from, payload, expected|
        user.update!(familiar_font_scale: from)
        run(payload)
        expect(user.reload.familiar_font_scale).to eq(expected), payload.inspect
      end
    end

    it "stays put at the end of the range" do
      user.update!(familiar_font_scale: User::FONT_SCALE_RANGE.max)

      run(direction: :bigger)

      expect(user.reload.familiar_font_scale).to eq(User::FONT_SCALE_RANGE.max)
    end

    # Said on the Mac, so it's the Mac's text that changes and nothing else.
    it "changes the size of the device the message came from", :aggregate_failures do
      user.update!(familiar_font_scale: 90)
      convo.messages.create!(
        user: user, direction: :outbound, body: "smaller text", metadata: { device: "mac" },
      )

      run(direction: :smaller)

      user.reload
      expect(user.familiar_font_scale("mac")).to eq(80)
      expect(user.familiar_font_scale("phone")).to eq(90)
      expect(MonitorChannel).to have_received(:broadcast_to).with(
        user, hash_including(data: hash_including(kind: :font_scale, scale: 80, device: "mac"))
      )
    end

    # The page is already open; a preference change they have to reload to see
    # is not the thing they asked for.
    it "pushes the change to the open app" do
      run(direction: :bigger)

      expect(MonitorChannel).to have_received(:broadcast_to).with(
        user, hash_including(data: hash_including(kind: :font_scale, scale: 110))
      )
    end
  end
end
