require "rails_helper"

# The browser's AgendaStore, run in node: what it lets a server answer change,
# and what it finds for a recurring series the server hasn't written rows for.
RSpec.describe "AgendaStore (JS-side)" do
  let(:result) { JsRunner.output("spec/javascript/agenda_store_runner.js", symbolize: true) }

  # A bad response must never wipe a populated offline cache, so each apply
  # checks the envelope (server_ts, day_key) and its collections before it
  # touches `state.items`.
  describe "server envelopes" do
    let(:envelopes) { result[:envelopes] }

    it "rejects every malformed bootstrap, delta and page, and keeps the cached item" do
      rejected = envelopes.keys.grep(/_rejects_/)

      kinds = rejected.map { |name| name.to_s.split("_").first }.uniq

      expect(kinds).to eq(%w[bootstrap delta page])
      rejected.each do |name|
        expect(envelopes[name]).to eq({ accepted: false, preserved_existing_item: true }), name.to_s
      end
    end

    it "takes up the account's zone from a delta, and keeps it when one doesn't say" do
      expect(result[:timezone]).to eq({ changed: "America/New_York", kept: "America/New_York" })
    end

    it "accepts a well-formed bootstrap, delta and page" do
      %i[bootstrap_accepts_valid delta_accepts_valid page_accepts_valid].each do |name|
        expect(envelopes[name][:accepted]).to be(true), name.to_s
      end
    end
  end

  # The store keeps a recurring series as a rule plus the rows the server has
  # materialized, about a day's worth, so a yearly birthday has no row for most
  # of the year. Search has to expand the rule as the day view does.
  describe "schedule occurrences" do
    let(:occurrences) { result[:occurrences] }

    it "finds a yearly series that has no materialized row anywhere" do
      dates = occurrences[:birthday_forward].pluck(:occurrence_date)

      expect(dates).to eq(%w[2026-10-14 2027-10-14])
    end

    # The Birthdays calendar is read-only, and a hit that didn't say so would
    # offer an Edit button in the details modal that can't work.
    it "hands back occurrence-shaped rows the renderer can draw, read-only where the agenda is" do
      expect(occurrences[:birthday_forward].first).to include(
        id:                 "p-149-2026-10-14",
        agenda_schedule_id: 149,
        all_day:            true,
        editable:           false,
      )
    end

    it "takes the most recent occurrence from a backwards window" do
      expect(occurrences[:birthday_back].pluck(:occurrence_date)).to eq(%w[2025-10-14])
    end

    it "skips the date a materialized row already covers" do
      dates = occurrences[:standup_forward].pluck(:occurrence_date)

      expect(dates).not_to include("2026-06-22")
      expect(dates.first).to eq("2026-06-29")
    end

    it "walks no rules for a predicate that matches nothing" do
      expect(occurrences[:no_match]).to be_empty
    end

    it "leaves the calendar's own range read alone" do
      expect(occurrences[:range_today].pluck(:id)).to eq(%w[5001])
    end
  end
  # Bootstrap says where the oldest item starts, so the device pulls the history
  # once and never asks for a month older than anything on the calendar.
  describe "history" do
    let(:history) { result[:history] }

    it "asks for nothing older on a calendar with no items" do
      expect(history[:no_history]).to eq([])
    end

    it "pulls the history a year at a time, down to the oldest item, and nothing after" do
      expect(history[:history_pull]).to eq(%w[
        from=2025-11-20&to=2026-11-20
        from=2024-11-19&to=2025-11-19
        from=2024-07-30&to=2024-11-18
      ])
      expect(history[:after_pull]).to eq([])
    end

    it "keeps the pulled history across launches until the set of calendars changes" do
      expect(history[:floor_next_launch]).to eq("2024-07-30")
      expect(history[:floor_new_calendar]).to eq("2026-11-21")
    end
  end

  describe "dates and clocks" do
    let(:dates) { result[:dates] }

    it "reads a time on the day the clocks change the way the server does" do
      dates[:epochs].each do |at, epoch|
        zone, day, time = at.to_s.split

        expect(epoch).to eq(ActiveSupport::TimeZone[zone].parse("#{day} #{time}").to_i), at.to_s
      end
    end

    it "draws a repeating event of several days that began before the range", :aggregate_failures do
      expect(dates[:into_week]).to eq(["p-1-2027-01-03"])
      expect(dates[:day_after]).to eq([])
      expect(dates[:ends_at_midnight]).to eq([])
    end

    it "ends an all-day one at midnight, over a clock change too" do
      zone = ActiveSupport::TimeZone["America/Denver"]

      expect(dates[:trip]).to eq(
        end_at: zone.local(2027, 3, 15).to_i, last_day: zone.local(2027, 3, 14).to_i,
      )
    end

    it "draws a time in the calendar owner's zone, once, and an all-day date on the same date", :aggregate_failures do
      expect(dates[:owner_zone]).to eq(
        [["p-1-2027-01-11", ActiveSupport::TimeZone["America/New_York"].local(2027, 1, 11, 1).to_i]],
      )
      expect(dates[:owner_zone_row]).to eq(["9"])
      expect(dates[:all_day_zone]).to eq(
        [["p-1-2027-01-10", ActiveSupport::TimeZone["America/Denver"].local(2027, 1, 10).to_i]],
      )
    end

    it "leaves the day one was moved from empty when it was moved out of the range" do
      expect(dates[:moved_away]).to eq([])
    end
  end

  it "keeps every invitation: waiting, answered, then the ones that are over" do
    expect(result[:invitations]).to eq(waiting: ["1"], answered: ["2", "3"], past: ["5", "4"])
  end
end
