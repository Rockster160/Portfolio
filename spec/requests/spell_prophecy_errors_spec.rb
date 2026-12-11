require "rails_helper"

# The editor's save button only shows a message when the response is non-2xx and
# carries `errors`. Rendering 200 with the unsaved record made a rejected save
# look accepted, which is the whole reason a bad prophecy went unnoticed.
RSpec.describe "Spell prophecy errors", type: :request do
  let(:user) { create(:user) }

  def sign_in_as(target)
    post login_path, params: { user: { username: target.username, password: "password123" } }
  end

  before do
    sign_in_as(user)
    user.anchors.create!(key: "sun:sunset").set_occurrence(1.hour.from_now, identifier: "today")
  end

  def spell_attrs(prophecy)
    { name: "Porch Lights", attunement: "incant:porch", code: "// noop", prophecy: prophecy }
  end

  describe "create" do
    it "reports an unreadable prophecy instead of pretending to save" do
      post arcana_spells_path, params: { spell: spell_attrs("sun:sunset-5") }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["errors"]).to be_present
      expect(user.spells.count).to eq(0)
    end

    # A placeholder written before its feeder saves fine and says so.
    it "saves against an anchor that doesn't exist yet, with a warning" do
      post arcana_spells_path, params: { spell: spell_attrs("school:bell-10m") }

      expect(response).to have_http_status(:ok)
      expect(user.spells.count).to eq(1)
      expect(response.parsed_body["warnings"].join).to include("school:bell")
    end

    it "saves a good anchor and reports the resolved run time" do
      post arcana_spells_path, params: { spell: spell_attrs("sun:sunset-5m") }

      expect(response).to have_http_status(:ok)
      expect(user.spells.sole.next_cast_at).to be_present
      expect(response.parsed_body["warnings"]).to be_empty
    end
  end

  describe "update" do
    let!(:spell) { user.spells.create!(spell_attrs("0 6 * * *")) }

    it "reports an unreadable prophecy and leaves the stored one alone" do
      patch arcana_spell_path(spell), params: { spell: { prophecy: "sun:sunset-5" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["errors"]).to be_present
      expect(spell.reload.prophecy).to eq("0 6 * * *")
    end

    it "accepts a switch to an anchor" do
      patch arcana_spell_path(spell), params: { spell: { prophecy: "sun:sunset-5m" } }

      expect(response).to have_http_status(:ok)
      expect(spell.reload.prophecy).to eq("sun:sunset-5m")
      expect(spell.next_cast_at).to be_present
    end
  end
end
