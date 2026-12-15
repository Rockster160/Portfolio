RSpec.describe Arcana::Runes::Tokenizing do
  include ActiveJob::TestHelper

  let(:execute) { ::Arcana.cast(user, code, input_data) }
  let(:user) { User.me }
  let(:input_data) { {} }
  let(:ctx) { execute.ctx }

  describe "#breakdown" do
    let(:code) {
      <<~'ARCANA'
        broken = Tokenizing.breakdown("event:name::food")::Hash
      ARCANA
    }

    it "returns the structured Breaker hash" do
      expect_successful_arcana
      expect(ctx[:vars][:broken][:value].deep_symbolize_keys).to eq(
        keys: { event: { contains: [{ keys: { name: { exact: ["food"] } } }] } },
      )
    end
  end

  describe "#parse" do
    let(:code) {
      <<~'ARCANA'
        parsed = Tokenizing.parse("person:chelsea:value")::Hash
      ARCANA
    }

    it "returns the literal nested data hash" do
      expect_successful_arcana
      expect(ctx[:vars][:parsed][:value].deep_symbolize_keys).to eq(person: { chelsea: "value" })
    end
  end

  describe "#match?" do
    let(:code) {
      <<~'ARCANA'
        data = Hash.new({
          k1 = Keyval.new("name", "food")::Keyval
        })::Hash
        matched = Tokenizing.match?("name::food", data)::Boolean
        missed = Tokenizing.match?("name::drink", data)::Boolean
      ARCANA
    }

    it "returns true/false based on whether the query matches" do
      expect_successful_arcana
      expect(ctx[:vars][:matched][:value]).to be(true)
      expect(ctx[:vars][:missed][:value]).to be(false)
    end
  end

  describe "#matchData" do
    let(:code) {
      <<~'ARCANA'
        data = Hash.new({
          k1 = Keyval.new("incant", "take 180 mg")::Keyval
        })::Hash
        captures = Tokenizing.matchData("incant:/(?<amount>\\d+)\\s*mg/", data)::Hash
      ARCANA
    }

    it "exposes regex named_captures" do
      expect_successful_arcana
      result = ctx[:vars][:captures][:value].deep_symbolize_keys
      expect(result[:named_captures][:amount]).to eq("180")
      expect(result[:match_list]).to include("180 mg")
    end
  end
end
