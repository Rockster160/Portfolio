# == Schema Information
#
# Table name: familiar_reminders
#
#  id                   :bigint           not null, primary key
#  user_id              :bigint           not null
#  conversation_id :bigint           not null
#  kind                 :string           default("reminder"), not null
#  body                 :text             not null
#  fire_at              :datetime         not null
#  fired_at             :datetime
#  cancelled_at         :datetime
#  metadata             :jsonb            not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  recurrence           :jsonb
#  last_fired_at        :datetime
#  notify_user_id       :bigint
#

require "rails_helper"

RSpec.describe FamiliarReminder do
  let(:user)  { create(:user) }
  let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }
  let(:zone)  { ActiveSupport::TimeZone[user.timezone] }

  # `created_at` is where an interval counts FROM when the rule doesn't name a
  # start of its own, so it has to be pinned for a spec that asserts on
  # particular dates - a reminder can't fire before it was set.
  def reminder(recurrence, body: "Grab my Loops")
    described_class.create!(
      user: user, conversation: convo, body: body,
      fire_at: zone.local(2026, 1, 1, 9, 0), recurrence: recurrence,
      created_at: zone.local(2026, 1, 1, 9, 0)
    )
  end

  # Reminders share the calendar's Recurrence: interval, nth-weekday, end dates
  # and excluded dates all apply.
  describe "#next_fire_at" do
    def next_after(recurrence, from)
      reminder(recurrence).next_fire_at(from: zone.parse(from))
    end

    it "finds the next fire across the shared recurrence vocabulary", :aggregate_failures do
      [
        # Daily, rolled forward once its hour has gone by, and kept while ahead.
        [{ freq: :daily, at: "09:00" }, "2026-03-04 09:01", "2026-03-05 09:00"],
        [{ freq: :daily, at: "09:00" }, "2026-03-04 08:59", "2026-03-04 09:00"],
        # Friday the 6th skips the weekend.
        [{ freq: :weekdays, at: "07:54" }, "2026-03-06 08:00", "2026-03-09 07:54"],
        [{ freq: :weekly, by_day: %w[mon wed], at: "18:00" }, "2026-03-04 19:00", "2026-03-09 18:00"],
        [{ freq: :monthly, by_set_pos: 2, by_day: %w[tue], at: "10:00" }, "2026-03-01 00:00", "2026-03-10 10:00"],
        [{ freq: :monthly, by_set_pos: -1, by_day: %w[fri], at: "17:00" }, "2026-03-01 00:00", "2026-03-27 17:00"],
        # Every other Tuesday, counting from where it started.
        [
          { freq: :custom, interval: 2, unit: :week, at: "10:00", starts_on: "2026-03-03" },
          "2026-03-04 00:00",
          "2026-03-17 10:00",
        ],
        [{ freq: :daily, at: "09:00", excluded_dates: ["2026-03-05"] }, "2026-03-04 10:00", "2026-03-06 09:00"],
        [{ freq: :daily, at: "09:00", until_on: "2026-03-05" }, "2026-03-06 00:00", nil],
      ].each do |rule, from, want|
        got = next_after(rule, from)&.strftime("%Y-%m-%d %H:%M")
        expect(got).to eq(want), "#{rule.inspect} from #{from}"
      end
    end

    it "is nil for a one-off" do
      expect(reminder(nil).next_fire_at).to be_nil
    end
  end

  # A row written by the previous release has to keep firing through the
  # deploy, so the old vocabulary is translated on READ rather than only by the
  # migration that cleans it up.
  describe "the shape reminders used to store" do
    it "reads every old frequency", :aggregate_failures do
      [
        [{ kind: "daily", at: "21:30" }, "2026-03-04 22:00", "2026-03-05 21:30"],
        [{ kind: "weekdays", at: "07:54" }, "2026-03-06 08:00", "2026-03-09 07:54"],
        [{ kind: "weekly", weekday: "wednesday", at: "20:00" }, "2026-03-04 21:00", "2026-03-11 20:00"],
        [{ kind: "monthly", day: 15, at: "09:00" }, "2026-03-16 00:00", "2026-04-15 09:00"],
      ].each do |rule, from, want|
        got = reminder(rule).next_fire_at(from: zone.parse(from)).strftime("%Y-%m-%d %H:%M")
        expect(got).to eq(want), rule.inspect
      end
    end

    it "translates it into the shared vocabulary" do
      converted = reminder({ kind: "weekly", weekday: "wednesday", at: "20:00" }).normalized_recurrence

      expect(converted).to include("freq" => "weekly", "by_day" => ["wed"], "at" => "20:00")
    end
  end

  # Asking again about something you already asked about is the normal shape of
  # a conversation, and Familiar has no lore of having set one that morning.
  describe ".clashing" do
    let(:noon) { zone.local(2026, 1, 1, 12, 0) }

    def one_off!(body, at: noon)
      described_class.create!(user: user, conversation: convo, body: body, fire_at: at)
    end

    def daily!(body, at: noon)
      described_class.create!(
        user: user, conversation: convo, body: body, fire_at: at,
        recurrence: { "freq" => "daily", "at" => "12:00", "starts_on" => "2026-01-01" },
      )
    end

    it "finds the same thing already set for the same minute" do
      existing = one_off!("Take the trash out")

      expect(described_class.clashing(user, "take the trash out", noon)).to eq(existing)
    end

    # Same minute alone would collapse two genuinely different reminders, and
    # losing a real one is worse than the double ping this exists to stop.
    it "leaves a different thing at the same minute alone" do
      one_off!("Take the trash out")

      expect(described_class.clashing(user, "call mom", noon)).to be_nil
    end

    it "leaves the same thing at a different minute alone" do
      one_off!("Take the trash out")

      expect(described_class.clashing(user, "take the trash out", noon + 1.hour)).to be_nil
    end

    # The minute window is what keeps a recurring one from matching on days it
    # isn't about to fire, so recurring reminders are compared like any other.
    it "catches a RECURRING one whose next fire is that minute" do
      existing = daily!("Check the bamboo tree and water all the plants.")

      expect(described_class.clashing(user, "Ping me when it's time to do the plant check.", noon))
        .to eq(existing)
    end

    it "still leaves a recurring one alone on a day it isn't about to fire" do
      daily!("Check the bamboo tree and water all the plants.")

      expect(described_class.clashing(user, "water the plants", noon + 1.day)).to be_nil
    end

    # Plural-vs-singular is how the same subject usually turns up twice, and
    # "plants" against "plant" shared no word at all.
    it "matches across a plural" do
      existing = one_off!("Water the plants")

      expect(described_class.clashing(user, "do the plant check", noon)).to eq(existing)
    end

    it "leaves short words unstemmed, so gas isn't ga" do
      one_off!("Get gas")

      expect(described_class.clashing(user, "check the ga meter", noon)).to be_nil
    end

    it "ignores one that already fired" do
      one_off!("Take the trash out").update!(fired_at: Time.current)

      expect(described_class.clashing(user, "take the trash out", noon)).to be_nil
    end

    it "ignores somebody else's" do
      other = create(:user)
      other_convo = other.conversations.create!(mode: :familiar, name: "Familiar")
      described_class.create!(user: other, conversation: other_convo, body: "Take the trash out", fire_at: noon)

      expect(described_class.clashing(user, "take the trash out", noon)).to be_nil
    end
  end

  # A reminder scheduled against a moment that MOVES. The anchor machinery and
  # its expression syntax already existed for prophecies and derived vows (see
  # docs/arcana_anchors.md); this is reminders using the same parser and the same
  # re-resolution.
  describe "anchored to a moving time" do
    let(:anchor) { Anchor.create!(user: user, key: "agenda:interview") }

    # Tomorrow, not today: an anchor only ever answers with what is still ahead,
    # so a fixture hour that has already gone by leaves every expression here
    # with nothing to resolve to.
    let(:noon)  { Time.current.tomorrow.change(hour: 12, min: 0) }
    let(:later) { noon + 2.days }

    def remind(expression, **attrs)
      # Validated on the way out: `fire_at` is derived, and running validation is
      # what fills it - for a caller that saves, and here.
      FamiliarReminder.new(
        { user: user, conversation: convo, body: "Grab the portfolio", anchor: expression }.merge(attrs),
      ).tap(&:valid?)
    end

    before { anchor.set_occurrence(noon, identifier: "1289") }

    it "takes its time from the anchor, with the offset applied either way" do
      reminder = remind("agenda:interview-30m")

      expect(reminder).to be_valid
      expect(reminder.fire_at).to be_within(1.second).of(noon - 30.minutes)
      expect(remind("agenda:interview+90m").fire_at).to be_within(1.second).of(noon + 90.minutes)
    end

    it "refuses a key nobody has created" do
      reminder = remind("agenda:dentist-30m")

      expect(reminder).not_to be_valid
      expect(reminder.errors[:anchor]).to be_present
    end

    it "refuses an expression that isn't one" do
      expect(remind("agenda:interview-5")).not_to be_valid
    end

    # A standing rule is a complete instruction on a week with nothing booked.
    it "parks a real key with nothing ahead of it" do
      anchor.occurrences.destroy_all

      reminder = remind("agenda:interview-30m")

      expect(reminder).to be_valid
      expect(reminder.fire_at).to be_nil
    end

    it "arms a parked one the moment something appears" do
      anchor.occurrences.destroy_all
      reminder = remind("agenda:interview-30m")
      reminder.save!

      anchor.set_occurrence(noon, identifier: "1289")

      expect(reminder.reload.fire_at).to be_within(1.second).of(noon - 30.minutes)
    end

    it "refuses a pinned one whose occurrence isn't there" do
      reminder = remind("agenda:interview[404]-30m")

      expect(reminder).not_to be_valid
      expect(reminder.errors[:anchor]).to be_present
    end

    it "is a standing rule when it names a class of occurrences, not when pinned to one" do
      expect(remind("agenda:interview-30m")).to be_recurring
      expect(remind("agenda:interview[1289]-30m")).not_to be_recurring
    end

    describe "where it rolls to" do
      it "re-asks the anchor for the one after this" do
        anchor.set_occurrence(later, identifier: "1402")
        reminder = remind("agenda:interview-30m")

        expect(reminder.next_fire_at(from: noon)).to be_within(1.second).of(later - 30.minutes)
      end

      it "has no next when it was about one occurrence" do
        anchor.set_occurrence(later, identifier: "1402")

        expect(remind("agenda:interview[1289]-30m").next_fire_at(from: noon)).to be_nil
      end
    end

    describe "when the thing it hangs off moves" do
      it "follows it" do
        reminder = remind("agenda:interview[1289]-30m")
        reminder.save!

        anchor.set_occurrence(noon + 3.hours, identifier: "1289")

        expect(reminder.reload.fire_at).to be_within(1.second).of(noon + 2.hours + 30.minutes)
      end

      it "moves a standing rule onto whatever is next now" do
        reminder = remind("agenda:interview-30m")
        reminder.save!

        anchor.set_occurrence(noon + 45.minutes, identifier: "1289")

        expect(reminder.reload.fire_at).to be_within(1.second).of(noon + 15.minutes)
      end

      # A class rule is about the next of them, so nothing ahead is a wait. Only
      # a PINNED one is over when its occurrence goes.
      it "parks a standing rule when the last one ahead goes away" do
        reminder = remind("agenda:interview-30m")
        reminder.save!

        anchor.occurrences.destroy_all

        expect(reminder.reload.fire_at).to be_nil
        expect(reminder.cancelled_at).to be_nil
        expect(FamiliarReminder.pending).to include(reminder)
      end

      it "is over, not instantly due, when the moment moves behind it" do
        reminder = remind("agenda:interview[1289]-30m")
        reminder.save!

        anchor.set_occurrence(2.days.ago, identifier: "1289")

        expect(reminder.reload.cancelled_at).to be_present
        expect(FamiliarReminder.pending).not_to include(reminder)
      end

      it "follows it without being asked, because saving an occurrence announces it" do
        reminder = remind("agenda:interview-30m")
        reminder.save!

        expect { anchor.set_occurrence(noon + 1.hour, identifier: "1289") }
          .to change { reminder.reload.fire_at }.to(be_within(1.second).of(noon + 30.minutes))
      end

      it "counts what it moved, for a row that went stale another way" do
        reminder = remind("agenda:interview-30m")
        reminder.save!
        reminder.update_columns(fire_at: noon) # rubocop:disable Rails/SkipsModelValidations

        expect(anchor.propagate!).to include(reminders: 1)
      end
    end
  end
end
