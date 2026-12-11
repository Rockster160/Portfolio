require "rails_helper"

RSpec.describe Arcana::Runes::Reading do
  let(:user) { User.me }

  def run(code, input={})
    ::Arcana.cast(user, code, input).ctx
  end

  def var(ctx, name)
    ctx.dig(:vars, name, :value)
  end

  it "validates record, latest and between" do
    code = <<~'ARCANA'
      saved = Reading.record("phone.battery", 80, "")::Hash
      last = Reading.latest("phone.battery")::Any
      now = Date.now()::Date
      rows = Reading.between("phone", now, now)::Array
    ARCANA

    expect { Arcana::Validator.validate!(code) }.not_to raise_error
  end

  it "records through the key's rule and reads the value back" do
    ReadingRule.create!(user: user, pattern: "phone", mode: :changed)

    ctx = run(
      <<~'ARCANA',
        first = Reading.record("phone.battery", 80, "")::Hash
        again = Reading.record("phone.battery", 80, "")::Hash
        last = Reading.latest("phone.battery")::Any
      ARCANA
    )

    expect(var(ctx, :again)).to include(key: "phone.battery", value: 80.0, count: 2)
    expect(var(ctx, :last)).to eq(80.0)
    expect(ReadingKey.find_by!(key: "phone.battery").readings.count).to eq(1)
  end

  it "fails the run with the reason when the value is the wrong kind" do
    Readings::Record.call(user, "phone.battery", 80)

    ctx = run(
      <<~'ARCANA',
        bad = Reading.record("phone.battery", "80%", "")::Hash
      ARCANA
    )

    expect(ctx[:error].to_s).to include("holds number values")
  end

  it "returns every row across a prefix inside the window" do
    at = 1.hour.ago
    Readings::Record.call(user, "tesla.tire_pressure.front_left", 2.9, at: at)
    Readings::Record.call(user, "tesla.tire_pressure.front_right", 2.8, at: at)
    Readings::Record.call(user, "tesla.odometer", 1000, at: at)
    Readings::Record.call(user, "tesla.tire_pressure.rear_left", 2.7, at: 3.days.ago)

    ctx = run(
      <<~'ARCANA',
        from = Date.ago(2, "hours")::Date
        later = Date.now()::Date
        rows = Reading.between("tesla.tire_pressure", from, later)::Array
      ARCANA
    )

    expect(var(ctx, :rows).pluck(:key)).to contain_exactly(
      "tesla.tire_pressure.front_left",
      "tesla.tire_pressure.front_right",
    )
  end
end
