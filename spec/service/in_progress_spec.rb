RSpec.describe InProgress do
  let(:user) { create(:user) }

  let(:pet) {
    user.archetypes.create!(
      name:       "Pet",
      definition: {
        traits:       [{ name: "nap_length", type: "duration", default: "2h" }],
        enchantments: [
          { name: "sleep", forms: [{ name: "awake" }, { name: "napping", color: "#818cf8" }] },
        ],
        shifts:       [
          {
            name:   "nap_toggle",
            routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }],
          },
        ],
        timers:       [
          { name: "wake", while: "napping", at: { amount: "nap_length" }, progress: true },
          { name: "stale", while: "napping", at: { amount: "6h" } },
        ],
      },
    )
  }

  def shift!(instance, name)
    Enchantments::Engine.new(Instance.find(instance.id)).shift!(name)
  end

  before { allow(AppPush).to receive(:reload_widgets_later) }

  it "counts down a timer set to show progress, from when its form began", :aggregate_failures do
    travel_to(Time.zone.parse("2026-12-28 13:00"))
    whisper = Enchantments::Engine.create!(user, pet, "Whisper")
    expect(described_class.items(user)).to be_empty

    shift!(whisper, :nap_toggle)

    expect(described_class.items(user)).to contain_exactly(
      hash_including(
        title:     "Whisper napping",
        color:     "#818cf8",
        starts_at: Time.zone.parse("2026-12-28 13:00"),
        ends_at:   Time.zone.parse("2026-12-28 15:00"),
      ),
    )
    expect(AppPush).to have_received(:reload_widgets_later).with([user]).at_least(:once)

    travel_to(Time.zone.parse("2026-12-28 15:10"))
    expect(described_class.items(user).pluck(:title)).to eq(["Whisper napping"])

    shift!(whisper, :nap_toggle)
    expect(described_class.items(user)).to be_empty
  end

  it "shows a print until its finish comes in", :aggregate_failures do
    travel_to(Time.zone.parse("2026-12-28 16:00"))
    start = user.action_events.create!(
      name:      "PrintStart",
      notes:     "panel-fit",
      data:      { estimated_seconds: 2460 },
      timestamp: 10.minutes.ago,
    )

    expect(described_class.items(user)).to contain_exactly(
      hash_including(
        title:     "panel-fit",
        starts_at: start.timestamp,
        ends_at:   start.timestamp + 41.minutes,
      ),
    )
    expect(AppPush).to have_received(:reload_widgets_later).with([user])

    finish = { start_event_id: start.id }
    user.action_events.create!(name: "PrintFinish", notes: "panel-fit", data: finish)
    expect(described_class.items(user)).to be_empty
  end

  def dishwasher(ends_at)
    user.progress_bars.create!(
      key:       "dishwasher",
      title:     "Dishwasher",
      starts_at: Time.current,
      ends_at:   ends_at,
    )
  end

  it "shows a spell's bar until cleared or an hour past its end", :aggregate_failures do
    travel_to(Time.zone.parse("2026-12-28 18:00"))
    bar = dishwasher(90.minutes.from_now)

    expect(described_class.items(user)).to contain_exactly(
      hash_including(title: "Dishwasher", source: "bar:dishwasher"),
    )

    travel_to(Time.zone.parse("2026-12-28 20:31"))
    expect(described_class.items(user)).to be_empty

    bar.update!(starts_at: nil, ends_at: nil)
    expect(described_class.sources(user)).to include(
      hash_including(id: "bar:dishwasher", name: "Dishwasher"),
    )
  end

  it "keeps only the sources a widget is set to show", :aggregate_failures do
    travel_to(Time.zone.parse("2026-12-28 13:00"))
    whisper = Enchantments::Engine.create!(user, pet, "Whisper")
    shift!(whisper, :nap_toggle)
    dishwasher(1.hour.from_now)

    only = described_class.items(user, only: ["instance:#{whisper.id}"])
    expect(only.pluck(:title)).to eq(["Whisper napping"])
    expect(described_class.items(user).pluck(:title)).to eq(["Dishwasher", "Whisper napping"])
  end
end
