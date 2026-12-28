require "rails_helper"

RSpec.describe "Signing in", type: :request do
  before { https! }

  it "turns away a login whose user is plain text rather than fields" do
    post login_path, params: { user: "admin", pass: "hunter2" }

    expect(response).to have_http_status(:bad_request)
  end

  it "still signs in with the usual fields" do
    user = create(:user, password: "password123", password_confirmation: "password123")

    post login_path, params: { user: { username: user.username, password: "password123" } }

    expect(response).to have_http_status(:redirect)
  end
end
