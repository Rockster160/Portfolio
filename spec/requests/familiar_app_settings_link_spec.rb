require "rails_helper"

# Hot links are set up before any phone signs in to the app, so the drawer's
# way to App Settings doesn't wait for one.
RSpec.describe "Familiar's App Settings link", type: :request do
  let(:user) { User.me }

  it "is in the drawer with no phone signed in" do
    host! "familiar.example.com"
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }

    get "/"

    rows = Nokogiri::HTML(response.body).css(".familiar-drawer-link")
    link = rows.find { |row| row.text.include?("App Settings") }
    expect([user.app_devices.count, link&.[]("href")]).to eq([0, app_settings_url(subdomain: false)])
  end

  # A device can open to a hearth, which has no drawer, so its foot carries the way there.
  it "is on a hearth" do
    host! "familiar.example.com"
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }
    hearth = user.conversations.create!(mode: :familiar, name: "Desk", metadata: { hearth: true })

    get "/hearth/#{hearth.id}"

    links = Nokogiri::HTML(response.body).css(".familiar-hearth-foot a")
    link = links.find { |row| row.text.include?("App Settings") }
    expect(link&.[]("href")).to eq(app_settings_url(subdomain: false))
  end
end
