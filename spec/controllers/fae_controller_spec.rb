require "rails_helper"

RSpec.describe FaeController, type: :controller do
  render_views

  let(:user) { create(:user) }

  before { sign_in user }

  def button_spell(monitor, name)
    Spell.create!(
      user:       user,
      name:       name,
      attunement: "monitor::fae-btn-#{monitor}",
      code:       "x = String.new(\"noop\")::String\n",
    )
  end

  def rendered_monitors
    response.body.scan(/data-monitor="([^"]+)"/).flatten
  end

  describe "GET #show" do
    it "is successful with no buttons set up yet" do
      get :show
      expect(response).to be_successful
      expect(rendered_monitors).to eq([])
    end

    # The buttons are created in prod by lib/scripts/fae_chore_buttons.rb, so
    # their ids aren't knowable here — the page keys off the monitor attunement
    # and renders them in BUTTON_MONITORS order regardless of id order.
    it "renders the button spells in BUTTON_MONITORS order, not id order" do
      described_class::BUTTON_MONITORS.reverse.each_with_index { |monitor, idx|
        button_spell(monitor, "Button #{idx}")
      }

      get :show
      expect(rendered_monitors).to eq(described_class::BUTTON_MONITORS.map { |m| "fae-btn-#{m}" })
    end

    it "skips buttons not created yet and monitor spells that aren't Fae buttons" do
      button_spell(:"laundry-mine", "Fae Laundry (Mine)")
      Spell.create!(user: user, name: "Other", attunement: "monitor::something-else", code: "")

      get :show
      expect(rendered_monitors).to eq(["fae-btn-laundry-mine"])
    end
  end
end
