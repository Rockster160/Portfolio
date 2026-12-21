require "rails_helper"

RSpec.describe "The running app's environment, as fingerprints", type: :request do
  let(:secret) { "k" * 32 }
  let(:admin) { User.me }
  let(:api_key) { ApiKey.create!(user: admin, name: "Laptop") }

  def ask(*names, key: api_key, secret: self.secret)
    post "/api/v1/env_fingerprints", params: { names: names },
      headers: { "Authorization" => "Bearer #{key.key}", "X-Fingerprint-Secret" => secret }
  end

  around do |example|
    previous = ENV.values_at("FP_SPEC_SET", "FP_SPEC_EMPTY")
    ENV["FP_SPEC_SET"] = "the-real-value"
    ENV["FP_SPEC_EMPTY"] = ""
    example.run
  ensure
    ENV["FP_SPEC_SET"], ENV["FP_SPEC_EMPTY"] = previous
  end

  it "answers set, empty and unset without the value", :aggregate_failures do
    ask("FP_SPEC_SET", "FP_SPEC_EMPTY", "FP_SPEC_MISSING")

    expected = OpenSSL::HMAC.hexdigest("SHA256", secret, "the-real-value")[0, 16]
    expect(response.parsed_body["fingerprints"]).to eq(
      "FP_SPEC_SET"     => expected,
      "FP_SPEC_EMPTY"   => "empty",
      "FP_SPEC_MISSING" => "unset",
    )
    expect(response.body).not_to include("the-real-value")
  end

  it "gives a different fingerprint under a different secret" do
    ask("FP_SPEC_SET")
    first = response.parsed_body.dig("fingerprints", "FP_SPEC_SET")
    ask("FP_SPEC_SET", secret: "z" * 32)

    expect(response.parsed_body.dig("fingerprints", "FP_SPEC_SET")).not_to eq(first)
  end

  it "refuses a short secret and anything that isn't a variable name", :aggregate_failures do
    ask("FP_SPEC_SET", secret: "short")
    expect(response).to have_http_status(:unprocessable_entity)

    ask("FP_SPEC_SET; rm")
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "answers only an admin" do
    someone = create(:user)
    ask("FP_SPEC_SET", key: ApiKey.create!(user: someone, name: "Laptop"))

    expect(response.parsed_body).not_to have_key("fingerprints")
  end
end
