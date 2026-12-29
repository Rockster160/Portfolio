require "rails_helper"

RSpec.describe Arcana::Runes::Progress do
  let(:user) { User.me }

  def run(code)
    ::Arcana.cast(user, code).ctx
  end

  def var(ctx, name)
    ctx.dig(:vars, name, :value)
  end

  before { allow(AppPush).to receive(:reload_widgets_later) }

  it "validates set, clear and list" do
    code = <<~ARCANA
      ends = Date.from_now(90, "minutes")::Date
      bar = Progress.set("Dishwasher", ends, "", "sf:dishwasher", "#60a5fa")::Hash
      bars = Progress.list()::Array
      gone = Progress.clear("Dishwasher")::Boolean
    ARCANA

    expect { Arcana::Validator.validate!(code) }.not_to raise_error
  end

  it "puts a bar up from now, moves it by name, and takes it down", :aggregate_failures do
    travel_to(Time.zone.parse("2026-12-28 18:00"))
    ctx = run(
      <<~ARCANA,
        ends = Date.from_now(90, "minutes")::Date
        first = Progress.set("Dishwasher", ends, "", "sf:dishwasher", "#60a5fa")::Hash
        later = Date.from_now(2, "hours")::Date
        moved = Progress.set("dishwasher", later)::Hash
        bars = Progress.list()::Array
      ARCANA
    )

    bar = user.progress_bars.sole
    expect(bar).to have_attributes(starts_at: Time.current, ends_at: 2.hours.from_now, icon: nil)
    expect(var(ctx, :bars).length).to eq(1)
    expect(AppPush).to have_received(:reload_widgets_later).with([user]).at_least(:once)

    cleared = var(run(%(gone = Progress.clear("Dishwasher")::Boolean)), :gone)
    again = var(run(%(gone = Progress.clear("Dishwasher")::Boolean)), :gone)
    expect([cleared, again]).to eq([true, false])
    expect(bar.reload.starts_at).to be_nil
  end

  it "refuses a bar that ends before it starts", :aggregate_failures do
    ctx = run(
      <<~ARCANA,
        ends = Date.ago(5, "minutes")::Date
        bar = Progress.set("Dishwasher", ends)::Hash
      ARCANA
    )

    expect(ctx[:error]).to include("A progress bar has to end after it starts")
    expect(Progress::Bar.where(user: user)).to be_empty
  end
end
