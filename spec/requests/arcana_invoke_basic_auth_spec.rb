require "rails_helper"

RSpec.describe "POST /arcana/invoke/:scope with HTTP Basic auth", type: :request do
  let(:user) { User.me }
  let(:password) { "password123" }
  let(:basic_auth) { Base64.encode64("#{user.username}:#{password}").strip }
  let(:auth_headers) { { "Authorization" => "Basic #{basic_auth}" } }

  before do
    user.update!(password: password, password_confirmation: password)
    user.spells.destroy_all
  end

  it "casts the spell attuned to the scope" do
    user.spells.create!(
      name:       "Basic Auth Attunement",
      attunement: "basic_auth_demo",
      enabled:    true,
      code:       <<~ARCANA.strip,
        ok = Universal.print("ran")::String
      ARCANA
    )

    expect {
      post "/arcana/invoke/basic_auth_demo",
        params: { payload: { foo: "bar" } },
        headers: auth_headers, as: :json
    }.to change { user.cast_logs.count }.by(1)

    expect(response).to have_http_status(:ok)
    cast_log = user.cast_logs.last
    expect(cast_log.invoked_scope).to eq("basic_auth_demo")
    expect(cast_log.auth_type).to eq("userpass")
    expect(cast_log.auth_type_id).to eq(user.id)
  end
end
