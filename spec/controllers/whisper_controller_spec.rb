require "rails_helper"

RSpec.describe WhisperController, type: :controller do
  render_views

  # The controller gates on literal ids, so the fixtures have to carry them.
  let(:owner) { User.find_by(id: 1) || create(:user, id: 1) }
  let(:caretaker) { User.find_by(id: 4) || create(:user, id: 4) }
  let(:stranger) { create(:user) }

  before do
    list = List.find_by(id: 360) || create(:list, id: 360, name: "Whisper TODO")
    UserList.find_or_create_by!(list: list, user: owner)
  end

  def button_spell(monitor, name)
    Spell.create!(
      user:       owner,
      name:       name,
      attunement: "monitor::whisper-btn-#{monitor}",
      code:       "x = String.new(\"noop\")::String\n",
    )
  end

  def rendered_monitors
    response.body.scan(/data-monitor="([^"]+)"/).flatten
  end

  describe "GET #show" do
    it "is successful with no buttons set up yet" do
      sign_in owner
      get :show

      expect(response).to be_successful
      expect(rendered_monitors).to eq([])
    end

    # The water button is created in prod by lib/scripts/whisper_water_button.rb,
    # so its id isn't knowable here — the page keys off the monitor attunement and
    # renders in BUTTON_MONITORS order regardless of id order.
    it "renders the button spells in BUTTON_MONITORS order, not id order" do
      described_class::BUTTON_MONITORS.reverse.each_with_index { |monitor, idx|
        button_spell(monitor, "Button #{idx}")
      }

      sign_in owner
      get :show

      expect(rendered_monitors).to eq(described_class::BUTTON_MONITORS.map { |m| "whisper-btn-#{m}" })
    end

    # Other `monitor::whisper-btn-*` spells exist that were never on the page.
    it "skips buttons not created yet and whisper-btn spells outside the allowlist" do
      button_spell(:water, "Whisper Water")
      button_spell(:walk, "Whisper Walk")

      sign_in owner
      get :show

      expect(rendered_monitors).to eq(["whisper-btn-water"])
    end

    it "shows a caretaker the page without the owner's buttons" do
      button_spell(:water, "Whisper Water")

      sign_in caretaker
      get :show

      expect(response).to be_successful
      expect(rendered_monitors).to eq([])
    end

    it "forbids anyone else" do
      sign_in stranger
      get :show

      expect(response).to have_http_status(:forbidden)
    end
  end
end
