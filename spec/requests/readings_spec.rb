require "rails_helper"

RSpec.describe "Readings", type: :request do
  let(:user) { User.me }
  let(:api_key) { user.api_keys.create!(name: "Mini") }
  let(:auth) { { "Authorization" => "Bearer #{api_key.key}" } }

  describe "POST /readings with an API key" do
    let(:headers) { auth.merge("Content-Type" => "application/json") }

    def post_reading(body, headers: self.headers)
      post readings_path, params: body.to_json, headers: headers
    end

    it "records one value through the key's rule and names its API key", :aggregate_failures do
      ReadingRule.create!(user: user, pattern: "house", mode: :changed)
      2.times { post_reading({ key: "house.upstairs.temperature", value: 71.5 }) }

      expect(response).to have_http_status(:created)
      expect(response.parsed_body).to include("value" => 71.5, "count" => 2, "extended" => true)
      key = ReadingKey.find_by!(user: user, key: "house.upstairs.temperature")
      expect(key.readings.count).to eq(1)
      expect(key.writer).to eq(api_key)
    end

    it "says why a value was refused" do
      post_reading({ key: "Upstairs Temp", value: 71 })

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["message"]).to include("lowercase")
    end

    it "refuses a request with no credentials" do
      anonymous = { "Content-Type" => "application/json" }
      post_reading({ key: "house.temp", value: 71 }, headers: anonymous)

      expect(response).to have_http_status(:unauthorized)
      expect(ReadingKey.count).to eq(0)
    end
  end

  describe "the page" do
    it "lists each key with its value and the rule governing it", :aggregate_failures do
      ReadingRule.create!(user: user, pattern: "tesla.tire_pressure", mode: :delta, threshold: 0.5)
      Readings::Record.call(user, "tesla.tire_pressure.front_left", 42.1)

      get readings_path, headers: auth

      expect(response.body).to include("tire_pressure.front_left")
      expect(response.body).to include("42.1")
      expect(response.body).to include("When it moves by 0.5 · from tesla.tire_pressure")
    end

    it "saves a key's name and deletes the key with its rows", :aggregate_failures do
      Readings::Record.call(user, "phone.battery", 80)
      key = ReadingKey.find_by!(key: "phone.battery")

      patch reading_key_path(key), params: { reading_key: { name: "Phone battery" } },
        as: :json, headers: auth
      expect(response.parsed_body).to include("name" => "Phone battery")

      delete reading_key_path(key), as: :json, headers: auth
      expect(ReadingKey.exists?(key.id)).to be(false)
      expect(Reading.count).to eq(0)
    end

    it "creates, edits and removes a rule", :aggregate_failures do
      created = { pattern: "tesla.location.", mode: "distance", threshold: "150" }
      post reading_rules_path, params: { reading_rule: created }, as: :json, headers: auth
      rule = ReadingRule.find_by!(user: user)
      saved = [rule.pattern, rule.mode, rule.threshold.to_f]
      expect(saved).to eq(["tesla.location", "distance", 150.0])

      edited = { mode: "changed", threshold: "" }
      patch reading_rule_path(rule), params: { reading_rule: edited }, as: :json, headers: auth
      expect(rule.reload.mode).to eq("changed")

      duplicate = { pattern: "tesla.location", mode: "every" }
      post reading_rules_path, params: { reading_rule: duplicate }, as: :json, headers: auth
      expect(response).to have_http_status(:unprocessable_entity)

      delete reading_rule_path(rule), as: :json, headers: auth
      expect(ReadingRule.count).to eq(0)
    end

    it "saves a rule's range and spike, and clears one left blank", :aggregate_failures do
      limits = { pattern: "hass.humidity", mode: "changed", minimum: "0", maximum: "100", spike: "" }
      post reading_rules_path, params: { reading_rule: limits }, as: :json, headers: auth
      expect(response.parsed_body).to include("minimum" => 0.0, "maximum" => 100.0, "spike" => nil)

      rule = ReadingRule.find_by!(user: user)
      backwards = { minimum: "100", maximum: "0" }
      patch reading_rule_path(rule), params: { reading_rule: backwards }, as: :json, headers: auth
      expect(response).to have_http_status(:unprocessable_entity)
      expect(rule.reload.maximum.to_f).to eq(100.0)
    end
  end
end
