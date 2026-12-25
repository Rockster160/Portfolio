require "rails_helper"

RSpec.describe "Familiar make_timer_page talent" do
  let(:user) { create(:user) }
  let(:chat) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }
  let(:talent) { Familiar::Talents[:make_timer_page] }

  def run(payload)
    normalized, errors = Familiar::Talents.validate_payload(talent, payload)
    raise errors.join(", ") if errors.any?

    ctx = Familiar::TalentContext.new(user, conversation: chat)
    resolved = normalized.merge(talent[:confirm].call(normalized, ctx)[:resolved])
    # The way a level-2 row reaches `execute`: through JSON and back.
    resolved = JSON.parse(resolved.to_json).symbolize_keys
    Interaction.start(user, source: :familiar) {
      talent[:execute].call(resolved, Familiar::TalentContext.new(user, conversation: chat))
    }
  end

  def page_named(name)
    user.timer_pages.find_by(name: name)
  end

  it "makes the page with its countdowns and counters in order and sends its link", :aggregate_failures do
    result = run({
      name:          "Game Night",
      countdowns:    { "Turn" => 2, "Plank" => 0.5 },
      counters:      "Sam, Alex",
      counter_start: 20,
    })

    expect(talent[:receipt].call(result, nil)).to eq(
      "Made the Game Night timer page ✓ http://localhost:3141/timers/page/game-night",
    )
    timers = page_named("Game Night").timers.ordered
    expect(timers.map { |timer| [timer.name, timer.kind] }).to eq([
      ["Turn", "countdown"],
      ["Plank", "countdown"],
      ["Sam", "counter"],
      ["Alex", "counter"],
    ])
    expect(timers.first(2).map(&:duration_ms)).to eq([120_000, 30_000])
    expect(timers.last(2).map { |timer| [timer.value, timer.reset_value] }).to eq([[20, 20], [20, 20]])
    expect(timers.none?(&:running?)).to be(true)
  end

  it "gives a second page of the same name its own address" do
    user.timer_pages.create!(name: "Catan", slug: "catan")

    result = run({ name: "Catan" })

    expect(result[:url]).to eq("http://localhost:3141/timers/page/catan-2")
  end

  it "takes the page and its timers away on a dispel", :aggregate_failures do
    run({ name: "Scores", counters: "Sam" })

    Dispel.call(user)

    expect(page_named("Scores")).to be_nil
    expect(user.timers.where(name: "Sam")).to be_empty
  end

  it "keeps the familiar's own page when a dispel takes away what first made it" do
    Interaction.start(user, source: :familiar) {
      Familiar::Timers.page_for(user)
      user.timer_pages.create!(name: "Scores", slug: "scores")
    }

    Dispel.call(user)

    expect(user.timer_pages.pluck(:slug)).to eq([Familiar::Timers::PAGE_SLUG])
  end

  it "lists the pages they have with their links, and never the familiar's own" do
    user.timer_pages.create!(name: "Catan", slug: "catan")
    Familiar::Timers.page_for(user)

    expect(talent[:roster].call(user)).to eq(["Catan (http://localhost:3141/timers/page/catan)"])
  end

  it "refuses a countdown with no length" do
    expect { run({ name: "Tea", countdowns: { "Green" => 0 } }) }.to raise_error(/Green needs a length/)
  end
end
