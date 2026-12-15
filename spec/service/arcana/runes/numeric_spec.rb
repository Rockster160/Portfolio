RSpec.describe Arcana::Runes::Numeric do
  include ActiveJob::TestHelper

  let(:execute) { ::Arcana.cast(user, code, input_data) }
  let(:user) { User.me }
  let(:code) { "" }
  let(:input_data) { {} }
  let(:ctx) { execute.ctx }

  # [Numeric]::number
  #   #new(Any::Numeric)
  #   #pi(TAB "π" TAB)
  #   #e(TAB "e" TAB)
  #   #inf()
  #   #rand(Numeric:min Numeric:max Numeric?:figures)
  #   .round(Numeric(0))
  #   .floor
  #   .ceil
  #   .op(["+" "-" "*" "/" "%" "^log"] Numeric)
  #   .op!(["+=" "-=" "*=" "/=" "%="] Numeric)
  #   .abs
  #   .sqrt
  #   .squared
  #   .cubed
  #   .log(Numeric)
  #   .root(Numeric)
  #   .exp(Numeric)
  #   .zero?::Boolean
  #   .even?::Boolean
  #   .odd?::Boolean
  #   .prime?::Boolean
  #   .whole?::Boolean
  #   .positive?::Boolean
  #   .negative?::Boolean

  context "basic operator" do
    let(:code) {
      <<-ARCANA
        j7fce = Numeric.new(2)::Numeric
        j7fcb = j7fce.op("*", 5)::Numeric
      ARCANA
    }

    it "sets the new value" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        j7fce: { class: :Numeric, value: 2 },
        j7fcb: { class: :Numeric, value: 10 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  context "set operator" do
    let(:code) {
      <<-ARCANA
        j7fce = Numeric.new(2)::Numeric
        j7fcb = j7fce.op!("*=", 5)::Numeric
      ARCANA
    }

    it "sets the new value to the old var" do
      expect_successful_arcana
      expect(ctx[:vars]).to match_hash({
        j7fce: { class: :Numeric, value: 10 },
        j7fcb: { class: :Numeric, value: 10 },
      })
      expect(ctx[:output]).to eq([])
    end
  end

  describe "op ^log" do
    it "computes log base n" do
      {
        "a = Numeric.new(8)::Numeric\nr = a.op(\"^log\", \"2\")::Numeric"   => 3.0,
        "a = Numeric.new(100)::Numeric\nr = a.op(\"^log\", \"10\")::Numeric" => 2.0,
      }.each { |code, expected|
        expect(::Arcana.cast(user, code, {}).ctx.dig(:vars, :r, :value)).to eq(expected), code
      }
    end
  end
end
