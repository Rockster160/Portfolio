require "rails_helper"

RSpec.describe "Lists app lists", type: :request do
  let(:user) { User.me }
  let(:token) { AppDevice.issue!(user, name: "Phone", app: "lists").last }
  let(:headers) { { "Authorization" => "Bearer #{token}" } }

  it "lists each list with its unchecked count and menu place", :aggregate_failures do
    list = user.lists.create!(name: "Groceries Widget Spec")
    list.list_items.create!(name: "Milk")
    list.list_items.create!(name: "Eggs").update!(deleted_at: Time.current)
    user.user_lists.find_by(list: list).update!(menu_position: 0, show_count: false)

    get "/api/ios/lists", headers: headers

    summary = response.parsed_body["lists"].find { |row| row["id"] == list.id }
    expect(summary).to include(
      "name"          => "Groceries Widget Spec",
      "unchecked"     => 1,
      "menu_position" => 0,
      "show_count"    => false,
    )
    expect(summary["url"]).to end_with("/lists/#{list.id}")
  end

  it "refuses without a device token" do
    get "/api/ios/lists"

    expect(response).to have_http_status(:unauthorized)
  end
end
