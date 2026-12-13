require "rails_helper"

RSpec.describe "Familiar app log times", type: :request do
  let(:user) { User.me }
  let(:token) { AppDevice.issue!(user, name: "Phone").last }

  it "gives each name's newest time from the past day, whatever its case" do
    user.action_events.create!(name: "Shower", timestamp: 3.hours.ago.change(usec: 0))
    newest = user.action_events.create!(name: "Shower", timestamp: 1.hour.ago.change(usec: 0))
    user.action_events.create!(name: "Teeth", timestamp: 2.days.ago)

    get "/api/ios/logs", params: { names: "shower,Teeth" }, headers: { "Authorization" => "Bearer #{token}" }

    expect(response.parsed_body["logged"]).to eq([
      { "name" => "shower", "at" => newest.timestamp.in_time_zone(user.timezone).iso8601 },
      { "name" => "Teeth", "at" => nil },
    ])
  end

  it "gives a log with notes the time of that one alone" do
    sprite = user.action_events.create!(name: "Drink", notes: "Sprite, Zero", timestamp: 2.hours.ago.change(usec: 0))
    user.action_events.create!(name: "Drink", notes: "Pepsi Zero", timestamp: 1.hour.ago)

    keys = ["drink\nsprite, zero", "drink\ncherry coke"].to_json
    get "/api/ios/logs", params: { keys: keys }, headers: { "Authorization" => "Bearer #{token}" }

    expect(response.parsed_body["logged"]).to eq([
      { "name" => "drink\nsprite, zero", "at" => sprite.timestamp.in_time_zone(user.timezone).iso8601 },
      { "name" => "drink\ncherry coke", "at" => nil },
    ])
  end
end
