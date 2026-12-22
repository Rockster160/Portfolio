require "rails_helper"

# check_weather is a READ: it resolves the place, fetches the reading, and hands
# it straight back as the talent's output, so the model writes its reply holding
# the numbers. No chip, no second turn.
RSpec.describe "check_weather talent" do
  let(:user)   { create(:user) }
  let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar", last_message_at: Time.current) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
  end

  def read(payload)
    Familiar::Oracle::Turn.resolve_talent(
      Familiar::Talents[:check_weather],
      { call_id: "call_1", name: :check_weather, arguments: payload },
      user: user, conversation: convo,
    )
  end

  it "hands home weather back in the same turn" do
    allow(WeatherService).to receive(:summary)
      .with(lat: WeatherService::HOME_LAT, lng: WeatherService::HOME_LNG, user: user)
      .and_return("currently 75°F, clear sky. today high 88°F / low 61°F.")

    result = read({})
    expect(result[:status]).to eq(:answered)
    expect(result[:reading]).to include("currently 75°F")
    expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
  end

  it "hands back the coming days as well, each by name" do
    allow(WeatherService).to receive(:summary).and_return("currently 38°F, snow.")
    allow(WeatherService).to receive(:week_days)
      .with(lat: WeatherService::HOME_LAT, lng: WeatherService::HOME_LNG, user: user)
      .and_return([
        { date: Date.new(2026, 11, 21), high: 36, low: 27, rain: 60, sky: "Snow", clouds: 56, notable: "snow" },
        { date: Date.new(2026, 11, 22), high: 41, low: 22, rain: 0, sky: "Clouds", clouds: 56, notable: nil },
      ])

    days = read({})[:days]

    expect(days.map { |day| day[:day] }).to eq(["Saturday", "Sunday"])
    expect(days.first).to include(high: 36, low: 27, rain: 60, sky: "Snow")
  end

  it "marks which day is today and which is tomorrow" do
    today = Familiar::Day.today(user)
    allow(WeatherService).to receive_messages(
      summary:   "currently 38°F, snow.",
      week_days: [today, today + 1, today + 2].map { |date| { date: date, high: 40, low: 30, rain: 0, sky: "Clear" } },
    )

    days = read({})[:days]

    expect(days.pluck(:when)).to eq(["today", "tomorrow", nil])
  end

  # Read off the list, a reply offered "Friday morning before the rain" for a
  # Friday it had just called 100% rain, and a Sunday that was snow.
  it "names the first day from today that is dry" do
    travel_to(Time.zone.parse("2026-12-03 18:00")) do
      allow(WeatherService).to receive(:summary).and_return("currently 40°F, rain.")
      allow(WeatherService).to receive(:week_days).and_return([
        { date: Date.new(2026, 12, 3), high: 45, low: 33, rain: 90, sky: "Rain" },
        { date: Date.new(2026, 12, 4), high: 45, low: 33, rain: 100, sky: "Rain" },
        { date: Date.new(2026, 12, 5), high: 35, low: 31, rain: 20, sky: "Snow" },
        { date: Date.new(2026, 12, 6), high: 32, low: 20, rain: 40, sky: "Clouds" },
        { date: Date.new(2026, 12, 7), high: 30, low: 23, rain: 10, sky: "Clouds" },
      ])

      result = read({})

      expect(result[:today]).to start_with("Thursday")
      expect(result[:next_dry]).to eq("Monday 2026-12-07")
    end
  end

  it "says there is no dry day rather than picking the least wet" do
    allow(WeatherService).to receive(:summary).and_return("currently 40°F, rain.")
    allow(WeatherService).to receive(:week_days).and_return([
      { date: Date.current, high: 45, low: 33, rain: 100, sky: "Rain" },
    ])

    expect(read({})[:next_dry]).to eq("none this week")
  end

  it "resolves a named saved place and reads it there" do
    contact = user.contacts.create!(name: "The Gym")
    contact.addresses.create!(user: user, street: "1 Fit Way", lat: 40.6, lng: -111.8, primary: true)
    allow(WeatherService).to receive(:summary).with(lat: 40.6, lng: -111.8, user: user).and_return("currently 70°F.")

    result = read(location: "the gym")
    expect(result[:place]).to eq("The Gym")
    expect(result[:reading]).to include("70°F")
  end

  it "reads a saved place named with its town at that place's own point" do
    falls = user.contacts.create!(name: "Horsetail Falls", nickname: "Plunge")
    falls.addresses.create!(
      user: user, street: "Horsetail Falls Trailhead, Alpine, UT  84004", lat: 40.4830, lng: -111.7504, primary: true,
    )
    allow(WeatherService).to receive(:summary).with(lat: 40.4830, lng: -111.7504, user: user).and_return("currently 60°F.")
    expect_any_instance_of(AddressBook).not_to receive(:geocode)

    ["Horsetail Falls, Alpine, UT", "the plunge"].each do |phrase|
      result = read(location: phrase)
      expect(result[:place]).to eq("Horsetail Falls"), phrase.inspect
      expect(result[:reading]).to include("60°F")
    end
  end

  # A lookup that didn't come back is NOT an answer, so it has to reach the
  # model as a failure — otherwise the model reports weather it never got.
  it "fails outright when it honestly can't resolve the place" do
    allow_any_instance_of(AddressBook).to receive(:geocode).and_return(nil)

    result = read(location: "somewhere imaginary")
    expect(result[:status]).to eq("failed")
  end
end
