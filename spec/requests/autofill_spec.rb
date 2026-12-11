require "rails_helper"

# The site turns autofill off on every field, except inside a form marked
# data-allow-autofill. Signing in and signing up are the forms that should keep
# it, so a saved password still fills there; everywhere else stays unmarked.
RSpec.describe "Forms that keep autofill", type: :request do
  let(:in_app) { { "User-Agent" => "Mozilla/5.0 (iPhone) AppleWebKit/605.1.15 ArcanaFamiliar" } }

  it "keeps it on the login, sign-up and app login forms", :aggregate_failures do
    get login_path
    expect(response.body).to include("data-allow-autofill")

    get register_path
    expect(response.body).to include("data-allow-autofill")

    get app_login_path, headers: in_app
    expect(response.body).to include("data-allow-autofill")
  end

  it "doesn't keep it on the Account page", :aggregate_failures do
    user = create(:user)
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }
    get account_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("change-password-fields")
    expect(response.body).not_to include("data-allow-autofill")
  end

  # The spell editor and the builder pages have layouts of their own, without the
  # site's main script, so they load the autofill one by itself.
  it "turns it off on the spell editor and the builder pages", :aggregate_failures do
    user = create(:user)
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }
    MealBuilder.create!(user: user, name: "Food", items: [])

    get new_arcana_spell_path
    expect(response.body).to match(%r{<script src="/assets/no_autofill[^"]*\.js"})

    get meal_builder_path("food")
    expect(response.body).to match(%r{<script src="/assets/no_autofill[^"]*\.js"})
  end
end
