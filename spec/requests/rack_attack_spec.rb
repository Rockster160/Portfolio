require "rails_helper"

# Requests turned away before they reach Rails, so a crawler never mints a
# guest account.
RSpec.describe "Rack::Attack blocklists", type: :request do
  around do |example|
    prior = Rack::Attack.enabled
    Rack::Attack.reset!
    Rack::Attack.enabled = true
    example.run
    Rack::Attack.enabled = prior
  end

  it "returns 403 to any address in a blocked crawler range, leaving the neighboring Meta ranges open" do
    expect {
      get "/action_events/calendar", env: { "REMOTE_ADDR" => "57.141.20.77" }
    }.not_to change(User, :count)

    expect(response).to have_http_status(:forbidden)

    get "/", env: { "REMOTE_ADDR" => "57.141.22.5" }

    expect(response).not_to have_http_status(:forbidden)
  end

  it "returns 403 for a cookieless /recipes/print, not for one carrying a session cookie" do
    expect { get "/recipes/print" }.not_to change(User, :count)

    expect(response).to have_http_status(:forbidden)

    get "/recipes/print", headers: { "Cookie" => "_Portfolio_session=whatever" }

    expect(response).not_to have_http_status(:forbidden)
  end
end
