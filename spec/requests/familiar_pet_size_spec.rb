require "rails_helper"

# The pet carries a stated size and the hero band follows it, so the size is a
# per-person preference set from a stepper.
RSpec.describe "Familiar pet size", type: :request do
  let(:user) { User.me }

  # The session cookie belongs to the host it was issued on, so anything
  # reading the page has to switch hosts BEFORE signing in.
  def sign_in
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  before { sign_in }

  # Set from a stepper, with nowhere to put an error - so it is clamped
  # rather than rejected, the same as the text size.
  it "defaults, round-trips and clamps the size without touching other preferences", :aggregate_failures do
    user.update!(familiar_prefs: { "font_scale" => 130 })
    expect(user.familiar_pet_scale).to eq(100)

    user.update!(familiar_pet_scale: 140)
    expect(user.reload.familiar_pet_scale).to eq(140)
    expect(user.familiar_font_scale).to eq(130)

    user.update!(familiar_pet_scale: 5_000)
    expect(user.reload.familiar_pet_scale).to eq(User::PET_SCALE_RANGE.max)

    user.update!(familiar_pet_scale: 1)
    expect(user.reload.familiar_pet_scale).to eq(User::PET_SCALE_RANGE.min)
  end

  it "stores a size from the endpoint and answers with the clamped value it stored", :aggregate_failures do
    post familiar_pet_scale_path, params: { scale: 80 }, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["scale"]).to eq(80)
    expect(user.reload.familiar_prefs["devices"].values).to eq([{ "pet_scale" => 80 }])
    # Only this browser's: the account's size, which others follow, is untouched.
    expect(user.familiar_pet_scale).to eq(100)

    post familiar_pet_scale_path, params: { scale: 9_000 }, as: :json

    expect(response.parsed_body["scale"]).to eq(User::PET_SCALE_RANGE.max)
  end

  # Rendered inline so the first paint is already the right size.
  it "carries the size on the page as a custom property before any JS runs" do
    user.update!(familiar_pet_scale: 70)
    host! "familiar.example.com"
    sign_in

    get "/"

    expect(response.body).to include("--familiar-pet-scale: 0.7")
    expect(response.body).to include('data-pet-scale="70"')
  end
end
