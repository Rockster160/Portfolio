require "rails_helper"

RSpec.describe QrLabelsController do
  let(:user) { create(:user, role: :admin) }

  before { post login_path, params: { user: { username: user.username, password: "password123" } } }

  describe "a game's label" do
    it "labels a game with its short link and name" do
      catan = user.game_templates.create!(name: "Catan")
      allow(QrLabel).to receive(:card).and_return("png")

      get qr_label_path(:game, game_id: catan.id)

      expect(QrLabel).to have_received(:card).with("rdjn.me/g/#{catan.short_key}", title: "Catan")
      expect(response.media_type).to eq("image/png")
    end
  end
end
