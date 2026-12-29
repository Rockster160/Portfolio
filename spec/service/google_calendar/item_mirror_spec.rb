require "rails_helper"

RSpec.describe GoogleCalendar::ItemMirror do
  let(:user) { create(:user) }
  let(:zone) { ActiveSupport::TimeZone[user.timezone] }
  let(:account) {
    GoogleAccount.create!(user: user, email: "me@example.com", access_token: "t", refresh_token: "r")
  }
  let(:agenda) {
    create(:agenda, user: user, source: :google, external_id: "cal-1", google_account: account)
  }
  let(:api) { instance_double(Oauth::GoogleApi) }

  before { allow(Oauth::GoogleApi).to receive(:for_account).and_return(api) }

  def series(**attrs)
    agenda.agenda_schedules.create!(
      kind:             :event,
      name:             "Trip",
      start_time:       "09:00",
      starts_on:        Date.new(2027, 1, 5),
      duration_minutes: 30,
      recurrence:       { freq: :weekly },
      external_uid:     "evt-series",
      **attrs,
    )
  end

  def patched(sched, attrs)
    body = nil
    allow(api).to receive(:patch_event) { |_calendar, _id, sent|
      body = sent
      {}
    }
    sched.update!(attrs)
    described_class.series_update!(sched, attrs)
    body
  end

  def refusal(klass, code, body: "{}")
    klass.new(instance_double(RestClient::Response, code: code, body: body, request: nil))
  end

  describe ".series_update!" do
    it "sends a rename without the times, even when the form sends those too" do
      expect(patched(series, { name: "Holiday", start_time: "09:00" })).to eq({ summary: "Holiday" })
    end

    it "sends an all-day series as dates, up to the day after it ends", :aggregate_failures do
      sched = series(all_day: true, start_time: "00:00", duration_minutes: 1440)
      body = patched(sched, { start_time: "00:00", duration_minutes: 2880 })

      expect(body[:start]).to include(date: "2027-01-05", dateTime: nil)
      expect(body[:end]).to include(date: "2027-01-07", dateTime: nil)
    end

    it "sends a new time with the zone it's in", :aggregate_failures do
      body = patched(series, { start_time: "10:00" })

      expect(body[:start]).to include(
        dateTime: zone.local(2027, 1, 5, 10).iso8601,
        timeZone: zone.tzinfo.name,
      )
      expect(body[:end]).to include(dateTime: zone.local(2027, 1, 5, 10, 30).iso8601)
    end

    it "says so when the calendar isn't connected any more" do
      sched = series
      agenda.update!(google_account: nil)

      expect { described_class.series_update!(sched.reload, { name: "Holiday" }) }.to raise_error(
        described_class::Failed, /isn't connected/
      )
    end
  end

  describe ".occurrence_attrs!" do
    it "clears the time when an event becomes all-day" do
      item = agenda.agenda_items.create!(
        kind: :event, name: "Trip", external_uid: "evt",
        start_at: zone.local(2027, 1, 5, 9), end_at: zone.local(2027, 1, 5, 10)
      )
      expect(api).to receive(:patch_event).with(
        "cal-1", "evt",
        {
          start: { date: "2027-01-05", dateTime: nil, timeZone: nil },
          end:   { date: "2027-01-06", dateTime: nil, timeZone: nil },
        }
      ).and_return({})

      described_class.occurrence_attrs!(
        item, { all_day: true, start_at: zone.local(2027, 1, 5), end_at: zone.local(2027, 1, 6) }
      )
    end
  end

  describe ".series_delete!" do
    it "takes the event off Google, and is done when it's gone already", :aggregate_failures do
      expect(api).to receive(:delete_event).with("cal-1", "new").and_return({})
      expect(described_class.series_delete!(agenda, "new")).to be(true)

      allow(api).to receive(:delete_event).and_raise(refusal(RestClient::Gone, 410))
      expect(described_class.series_delete!(agenda, "new")).to be(true)
    end

    it "leaves the failure it follows as the one that's raised" do
      allow(api).to receive(:delete_event).and_raise(RestClient::Exceptions::ReadTimeout)

      expect(described_class.series_delete!(agenda, "new")).to be(false)
    end
  end

  describe "whether a refusal can pass" do
    def temporary?(error)
      allow(api).to receive(:insert_event).and_raise(error)
      described_class.insert!(agenda, { summary: "Trip" })
    rescue described_class::Failed => e
      e.temporary?
    end

    it "is temporary for a timeout, a limit or trouble at Google, and nothing else", :aggregate_failures do
      limited = '{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}'
      expect(temporary?(RestClient::Exceptions::ReadTimeout.new)).to be(true)
      expect(temporary?(refusal(RestClient::TooManyRequests, 429))).to be(true)
      expect(temporary?(refusal(RestClient::ServiceUnavailable, 503))).to be(true)
      expect(temporary?(refusal(RestClient::Forbidden, 403, body: limited))).to be(true)

      expect(temporary?(refusal(RestClient::Forbidden, 403))).to be(false)
      expect(temporary?(refusal(RestClient::BadRequest, 400))).to be(false)
      expect(temporary?(refusal(RestClient::Gone, 410))).to be(false)
    end

    it "is temporary when looking up the date is what timed out" do
      allow(api).to receive(:list_event_instances).and_raise(RestClient::Exceptions::ReadTimeout)
      phantom = series.build_phantom(Date.new(2027, 1, 12))

      expect { described_class.occurrence_id!(phantom) }.to raise_error(described_class::Failed) { |error|
        expect(error).to be_temporary
      }
    end
  end
end
