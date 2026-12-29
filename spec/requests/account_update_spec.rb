require "rails_helper"

RSpec.describe "Changing an account", type: :request do
  let(:user) { create(:user) }

  before do
    https!
    sign_in(user)
  end

  def update_account(attrs)
    patch user_path(user), params: { user: attrs }
    follow_redirect! if response.redirect?
    response.body
  end

  it "says the password was changed" do
    changes = { current_password: "password123", password: "newpassword1", password_confirmation: "newpassword1" }

    expect(update_account(changes)).to include("Password changed")
    expect(User.attempt_login(user.username, "newpassword1")).to eq(user)
  end

  it "says so when anything else was", :aggregate_failures do
    page = update_account(phone: "3852599640")

    expect(page).to include("Account updated")
    expect(page).not_to include("Password changed")
  end

  it "refuses a new password without the current one", :aggregate_failures do
    changes = { password: "newpassword1", password_confirmation: "newpassword1" }

    [changes, { current_password: "wrong", **changes }].each { |attrs|
      page = update_account(attrs)

      expect(page).not_to include("Password changed")
      expect(page).to include("Current password wasn&#39;t right.")
      expect(User.attempt_login(user.username, "password123")).to eq(user)
    }
  end
end
