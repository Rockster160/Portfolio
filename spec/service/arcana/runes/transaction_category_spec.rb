require "rails_helper"

RSpec.describe Arcana::Runes::TransactionCategory do
  let(:user) { User.me }

  let(:code) {
    <<~'ARCANA'
      cats = TransactionCategory.all()::Array
      colors = TransactionCategory.colors()::Hash
      known = TransactionCategory.valid("groceries")::Boolean
      unknown = TransactionCategory.valid("Extra Expense")::Boolean
      fallback = TransactionCategory.default()::String
    ARCANA
  }

  it "validates as Arcana code" do
    expect { Arcana::Validator.validate!(code) }.not_to raise_error
  end

  # The same list Rails renders, not a copy, so the two can't drift.
  it "hands Arcana the vocabulary Rails renders, its colors, and a validity check", :aggregate_failures do
    vars = ::Arcana.cast(user, code).ctx[:vars]

    expect(vars.dig(:cats, :value)).to eq(::TransactionCategory.options.map(&:last))
    expect(vars.dig(:cats, :value)).to match_array(::TransactionCategory::ALL.map(&:to_s))
    expect(vars.dig(:colors, :value)["eat out"]).to eq("#D95926")
    expect(vars.dig(:known, :value)).to be(true)
    expect(vars.dig(:unknown, :value)).to be(false)
    expect(vars.dig(:fallback, :value)).to eq(::TransactionCategory::DEFAULT.to_s)
  end
end
