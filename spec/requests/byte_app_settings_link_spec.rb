require "rails_helper"

# Hot links are set up before any phone signs in to the app, so the drawer's
# way to App Settings doesn't wait for one.
RSpec.describe "Byte's App Settings link", type: :request do
  let(:user) { User.me }

  it "is in the drawer with no phone signed in" do
    host! "byte.example.com"
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }

    get "/"

    rows = Nokogiri::HTML(response.body).css(".byte-drawer-link")
    link = rows.find { |row| row.text.include?("App Settings") }
    expect([user.app_devices.count, link&.[]("href")]).to eq([0, app_settings_url(subdomain: false)])
  end

  # A device can open to a board, which has no drawer, so its foot carries the way there.
  it "is on a board" do
    host! "byte.example.com"
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }
    board = user.byte_conversations.create!(mode: :buddy, name: "Desk", metadata: { board: true })

    get "/board/#{board.id}"

    links = Nokogiri::HTML(response.body).css(".byte-board-foot a")
    link = links.find { |row| row.text.include?("App Settings") }
    expect(link&.[]("href")).to eq(app_settings_url(subdomain: false))
  end
end
