require "rails_helper"

RSpec.describe "Speaking a command", type: :request do
  let(:user) { User.me }
  let(:api_key) { ApiKey.create!(user: user, name: "Button panel") }

  it "counts a command sent with an API key as something the person did" do
    post "/speak", params: { message: "log Drink Mtn Dew Zero" },
      headers: { "Authorization" => "Bearer #{api_key.key}" }

    pressed = Interaction.where(user: user).find_by(label: "log Drink Mtn Dew Zero")
    expect(pressed).to have_attributes(source: "words", kind: "direct")
  end
end
