require "rails_helper"

# rubocop:disable Style/RedundantHeredocDelimiterQuotes
RSpec.describe Arcana::Runes::Oracle do
  let(:user) { User.me }

  before do
    user.ciphers.create!(name: "OpenAI", value: "sk-test")
    user.oracles.create!(name: "Calories", instructions: "Estimate calories as JSON.")
  end

  def run(code)
    ::Arcana.cast(user, code)
  end

  it "asks through a connection paid for by the named cipher" do
    allow(OracleRequest).to receive(:call).with("sk-test", "Hello?", instructions: nil, json: false, user: user).and_return("Hi!")

    exe = run(<<~'ARCANA')
      oracle = Oracle.connection("openai")::Oracle
      a = oracle.ask("Hello?")::String
    ARCANA

    expect(exe.ctx.dig(:vars, :a, :value)).to eq("Hi!")
  end

  it "keeps the key itself out of the run" do
    allow(OracleRequest).to receive(:call).and_return("Hi!")

    exe = run(<<~'ARCANA')
      oracle = Oracle.connection("OpenAI")::Oracle
      a = oracle.ask("Hello?")::String
      p = Universal.print("#{oracle}")::String
    ARCANA

    expect(exe.ctx.to_s).not_to include("sk-test")
  end

  it "consults a saved oracle, found regardless of case" do
    allow(OracleRequest).to receive(:call).with(
      "sk-test",
      "Food: Betos Burrito",
      instructions: "Estimate calories as JSON.",
      json:         true,
      user:         user,
    ).and_return({ "calories" => 850, "explanation" => "Full burrito" })

    exe = run(<<~'ARCANA')
      oracle = Oracle.connection("OpenAI")::Oracle
      est = oracle.consultJson("calories", "Food: Betos Burrito")::Hash
      cals = est.get("calories")::Numeric
    ARCANA

    expect(exe.ctx.dig(:vars, :cals, :value)).to eq(850)
  end

  it "fails the run, by name, on an oracle that doesn't exist" do
    exe = run(<<~'ARCANA')
      oracle = Oracle.connection("OpenAI")::Oracle
      a = oracle.consult("Nope", "x")::String
    ARCANA

    expect(exe.ctx[:error]).to include("No oracle named \"Nope\"")
  end

  it "fails the run, by name, on a cipher that doesn't exist" do
    exe = run(<<~'ARCANA')
      oracle = Oracle.connection("Anthropic")::Oracle
      a = oracle.ask("Hello?")::String
    ARCANA

    expect(exe.ctx[:error]).to include("No cipher named \"Anthropic\"")
  end
end
# rubocop:enable Style/RedundantHeredocDelimiterQuotes
