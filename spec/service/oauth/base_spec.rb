require "rails_helper"

RSpec.describe Oauth::Base do
  describe ".from_jwt" do
    let(:user) { create(:user, phone: "5550000099") }

    # Callsites use `&.code =`, so a bad token is nil rather than a DecodeError.
    it "returns nil for a nil, blank or malformed token" do
      [nil, "", "   ", "not.a.jwt", "garbage"].each do |token|
        expect(Oauth::GoogleApi.from_jwt(token)).to be_nil, token.inspect
      end
    end

    it "returns nil for a JWT signed with a different secret" do
      foreign = JWT.encode(
        { user_id: user.id, service: "google_api", timestamp: Time.now.to_i },
        "different-secret",
        "HS256",
      )
      expect(Oauth::GoogleApi.from_jwt(foreign)).to be_nil
    end

    it "returns nil for a JWT older than STATE_JWT_TTL" do
      stale = JWT.encode(
        { user_id: user.id, service: "google_api", timestamp: (Oauth::Base::STATE_JWT_TTL + 1.minute).ago.to_i },
        Rails.application.secret_key_base,
        "HS256",
      )
      expect(Oauth::GoogleApi.from_jwt(stale)).to be_nil
    end

    it "returns nil when service doesn't match the class" do
      mismatched = JWT.encode(
        { user_id: user.id, service: "spotify_api", timestamp: Time.now.to_i },
        Rails.application.secret_key_base,
        "HS256",
      )
      expect(Oauth::GoogleApi.from_jwt(mismatched)).to be_nil
    end

    it "returns an instance for a fresh, well-formed token" do
      api = Oauth::GoogleApi.new(user)
      decoded = Oauth::GoogleApi.from_jwt(api.jwt)
      expect(decoded).to be_a(Oauth::GoogleApi)
    end
  end

  describe "where credentials live" do
    let(:user) { create(:user) }
    let(:api) { described_class.new(user, service: "spotify_api") }

    def cipher(field) = user.ciphers.named("oauth:spotify_api:#{field}")
    def crystal = user.crystals.by(:oauth).reload.data.to_h.deep_stringify_keys["spotify_api"].to_h

    it "keeps the secret fields encrypted in the user's ciphers, never in the crystal" do
      api.client_id = "client-123"
      api.client_secret = "shh"
      api.access_token = "acc"
      api.refresh_token = "ref"
      api.id_token = "idt"

      expect(cipher(:client_secret).value).to eq("shh")
      expect(cipher(:access_token).value).to eq("acc")
      expect(crystal).to eq("client_id" => "client-123")
    end

    it "reads them back through a fresh instance" do
      api.client_secret = "shh"
      api.access_token = "acc"

      fresh = described_class.new(user, service: "spotify_api")
      expect(fresh.client_secret).to eq("shh")
      expect(fresh.access_token).to eq("acc")
      expect(fresh.base_headers[:Authorization]).to eq("Bearer acc")
    end

    it "writes the tokens an exchange hands back into ciphers" do
      allow(Api).to receive(:post).and_return({ access_token: "new-acc", refresh_token: "new-ref" })

      api.refresh

      expect(cipher(:access_token).value).to eq("new-acc")
      expect(cipher(:refresh_token).value).to eq("new-ref")
      expect(crystal).not_to have_key("access_token")
    end

    it "updates one row per field rather than piling them up" do
      api.access_token = "one"
      api.access_token = "two"

      expect(user.ciphers.where("name LIKE 'oauth:%'").count).to eq(1)
      expect(cipher(:access_token).value).to eq("two")
    end

    it "leaves the secret out of the hash Arcana carries around" do
      api.client_secret = "shh"

      expect(api.to_h.to_s).not_to include("shh")
    end
  end
end
