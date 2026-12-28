require "rails_helper"

# A request is the person its session says, or its signed cookie when the
# browser dropped the session. Never a bare id a client put in a cookie.
RSpec.describe "Who a request is signed in as", type: :request do
  before { https! }

  let(:owner) { create(:user, username: "owner") }
  let(:other) { create(:user, username: "other") }

  it "never takes a bare user id cookie as a sign-in", :aggregate_failures do
    %i[current_user_id user_id].each { |name|
      get agenda_account_path, headers: { "Cookie" => "#{name}=#{owner.id}" }

      expect(response).to have_http_status(:redirect)
      expect(response.body).not_to include(owner.username)
    }
  end

  it "stays the person who signed in, whatever the id cookie says" do
    sign_in(other)
    cookies[:current_user_id] = owner.id.to_s

    get agenda_account_path

    expect(response.body).to include(%(panel-static">other<))
    expect(response.body).not_to include(%(panel-static">owner<))
  end

  describe "owner-only routes" do
    it "never open on a bare user id cookie", :aggregate_failures do
      ["/system", "/sidekiq", "/pghero"].each { |path|
        get path, headers: { "Cookie" => "current_user_id=#{User.me.id}" }

        expect(response).not_to have_http_status(:ok), path
      }
    end

    it "open for the owner signed in" do
      sign_in(User.me)

      get "/system"

      expect(response).to have_http_status(:ok)
    end
  end
end
