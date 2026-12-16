require "rails_helper"

# When Familiar comes back to something on its own.
#
# The design constraint that shapes all of this: there is NO quota. A person
# with nothing worth following up gets nothing; a person with a sick cat and a
# parent in hospital gets both. What keeps it from being annoying is spacing and
# ordering, not a cap — a cap with an empty slot in it is an invitation to
# invent something to put there.
RSpec.describe Familiar::CheckIns do
  let(:user)  { User.me }
  let(:convo) { user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }

  def followup(content, severity: 60, check_in_at: 2.hours.from_now, **attrs)
    user.lore.create!(
      kind: :followup, content: content, severity: severity, check_in_at: check_in_at, **attrs
    )
  end

  before do
    Lore.where(user: user).destroy_all
    convo
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(Familiar::CompanionRelay).to receive(:conversation_for).and_return(convo)
    # The last look before sending has its own spec; here every check-in passes it.
    allow(Familiar::CheckInReview).to receive(:ask?).and_return(true)
  end

  describe "placement in the day" do
    it "lands inside a band, never at an arbitrary minute" do
      placed = described_class.place(Time.current + 5.days, user: user)
      hour   = placed.in_time_zone(user.timezone).hour

      expect(described_class::BANDS.values.any? { |b| b.cover?(hour) }).to be(true)
      expect(placed.min).to eq(0)
    end

    it "never places a check-in before the moment it was asked to" do
      target = Time.current + 3.days

      expect(described_class.place(target, user: user)).to be >= target
    end

    # Late in the evening, a target later tonight is past tonight's last band
    # and rolls to tomorrow - where a re-plan has to find it already placed,
    # not roll it another day.
    it "answers the same time when asked to place a time it already placed" do
      zone  = ActiveSupport::TimeZone[user.timezone]
      now   = zone.local(2026, 8, 20, 21, 15, 0)
      first = described_class.place(zone.local(2026, 8, 20, 23, 30, 0), user: user, now: now)

      expect(first).to eq(zone.local(2026, 8, 21, 18, 0, 0))
      expect(described_class.place(first, user: user, now: now + 1.minute)).to eq(first)
    end

    it "rolls past a band that has already gone by rather than going backwards" do
      zone   = ActiveSupport::TimeZone[user.timezone]
      late   = zone.local(2026, 8, 20, 23, 30, 0)
      placed = described_class.place(late, user: user, now: late)

      expect(placed).to be > late
    end
  end

  describe "no quota, but spacing" do
    it "gives a person with several real concerns all of them" do
      followup("the cat is in hospital", severity: 70)
      followup("mum broke her leg", severity: 85)
      followup("the deck project stalled", severity: 40)

      described_class.replan!(user)

      expect(Lore.where(user: user).where.not(check_in_at: nil).count).to eq(3)
    end

    it "never lands two in one sitting" do
      3.times { |i| followup("thing #{i}", severity: 50 + i) }

      described_class.replan!(user)

      times = Lore.where(user: user).order(:check_in_at).pluck(:check_in_at)
      times.each_cons(2) { |a, b| expect(b - a).to be >= described_class::MIN_GAP }
    end

    # The mother-vs-cat case: a weightier arrival takes the near slot and the
    # lesser one moves. Nothing is dropped.
    it "lets a weightier concern take the near slot and pushes the lighter one back" do
      cat = followup("the cat is sick", severity: 50)
      leg = followup("mum broke her leg", severity: 90)

      described_class.replan!(user)

      expect(leg.reload.check_in_at).to be < cat.reload.check_in_at
    end

    # MIN_GAP spaces check-ins from EACH OTHER, not from `now`.
    describe "the first one, with nothing to be spaced from" do
      # Mid-morning. "3 hours from now" has to land inside the same day for the
      # question to be about spacing at all - run in the evening it is pushed
      # out by the quiet-hours clamp, which is a different rule doing its job.
      around { |example| travel_to(Time.utc(2026, 9, 4, 15, 0)) { example.run } }

      it "is not pushed a day out when there is no previous check-in" do
        lore = followup("grandson's dinner tonight", check_in_at: 3.hours.from_now)

        described_class.replan!(user)

        expect(lore.reload.check_in_at).to be < 20.hours.from_now
      end

      it "is still not pushed out when the last check-in was days ago" do
        Lore.where(user: user).destroy_all
        followup("an old one", check_in_at: 6.days.ago, checked_in_at: 6.days.ago)
        lore = followup("grandson's dinner tonight", check_in_at: 3.hours.from_now)

        described_class.replan!(user)

        expect(lore.reload.check_in_at).to be < 20.hours.from_now
      end

      # The spacing it DOES owe: a check-in an hour ago means the next waits.
      it "still spaces off a check-in that just happened" do
        followup("an earlier one", check_in_at: nil, checked_in_at: 1.hour.ago)
        lore = followup("the new one", check_in_at: 2.hours.from_now)

        described_class.replan!(user)

        expect(lore.reload.check_in_at).to be >= 1.hour.ago + described_class::MIN_GAP
      end
    end
  end

  # Every time here is UTC on purpose: that is what `Time.current` hands this
  # code in production, because there is no `config.time_zone`. Days are
  # counted in the person's zone, where 6pm MDT is already tomorrow in UTC.
  describe "how long it says something has been waiting" do
    # 31 Aug 2:05 PM MDT, and 1 Sep 6:00 PM MDT.
    let(:created_utc) { Time.utc(2026, 8, 31, 20, 5) }
    let(:seeded_utc)  { Time.utc(2026, 9, 2, 0, 0) }

    it "counts local days, not UTC ones" do
      [
        [created_utc, seeded_utc, "since yesterday"],
        # 9am MDT to 8pm MDT on the same day.
        [Time.utc(2026, 9, 1, 15, 0), Time.utc(2026, 9, 2, 2, 0), "today"],
        [Time.utc(2026, 8, 29, 20, 5), seeded_utc, "3 days"],
      ].each { |created, at, label|
        expect(followup("the dinner", created_at: created).waiting_label(at)).to eq(label)
      }
    end

    it "hands the model the local day it was noted, today's, and the same count" do
      lore = followup("the dinner", created_at: created_utc)

      seed = described_class.send(:seed, lore, seeded_utc)

      expect(seed).to include("31 August", "1 September", "since yesterday")
      expect(seed).not_to include("2 days")
    end
  end

  describe "severity is not the running order" do
    # Severe now, actionable next week. A queue sorted on severity alone asks
    # about next week's surgery tomorrow.
    it "puts a live lesser concern ahead of a weightier one that isn't live yet" do
      surgery = followup("mum's surgery", severity: 90, relevant_at: 7.days.from_now)
      today   = followup("rough day at work", severity: 45)

      described_class.replan!(user)

      expect(today.reload.check_in_at).to be < surgery.reload.check_in_at
    end

    it "never schedules one before it becomes relevant" do
      surgery = followup("mum's surgery", severity: 90, relevant_at: 7.days.from_now)

      described_class.replan!(user)

      expect(surgery.reload.check_in_at).to be >= surgery.relevant_at
    end
  end

  describe "what is even a candidate" do
    it "ignores anything below the severity floor" do
      trivial = followup("they like big mugs", severity: 5)

      expect(trivial.check_in_candidate?).to be(false)
      expect(described_class.due(user)).to be_empty
    end

    it "ignores anything already resolved or dropped" do
      followup("sorted itself out", check_in_at: 1.hour.ago).update!(status: :done)

      expect(described_class.due(user)).to be_empty
    end

    it "closes one that expired instead of asking about it" do
      lore = followup("only true for a while", check_in_at: 1.hour.ago, expires_at: 1.day.ago)

      expect(described_class.due(user)).to be_empty
      expect(described_class.fire!(lore)).to eq(:closed)
    end

    it "sends nothing when the last look settles it some other way" do
      lore = followup("interview with Brightwheel", severity: 20, check_in_at: 1.hour.ago, relevant_at: 1.day.ago)
      allow(Familiar::CheckInReview).to receive(:ask?).and_return(false)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

      expect(described_class.fire!(lore)).to eq(:reviewed)
      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
    end

    it "spreads the days after a date over afternoons and evenings", :aggregate_failures do
      date   = Time.current + 5.days
      placed = 40.times.map { |seed| described_class.after_date(date, user: user, random: Random.new(seed)) }
      days   = placed.map { |at| (at.in_time_zone(user.timezone).to_date - date.in_time_zone(user.timezone).to_date).to_i }
      hours  = placed.map { |at| at.in_time_zone(user.timezone).hour }
      bands  = [described_class::BANDS[:afternoon], described_class::BANDS[:evening]]

      expect(days.uniq.sort).to eq(described_class::AFTER_DATE_DAYS.to_a)
      expect(hours).to all(satisfy { |hour| bands.any? { |band| band.cover?(hour) } })
      expect(hours.uniq.length).to be > 2
    end

    it "asks how a dated follow-up went once its date has been" do
      lore = followup("interview with Brightwheel", severity: 20, check_in_at: 1.hour.ago, relevant_at: 1.day.ago)

      expect(described_class.due(user)).to eq([lore])
    end

    it "never schedules one for a dated follow-up whose date went by unarmed" do
      followup("interview with Brightwheel", severity: 35, check_in_at: nil, relevant_at: 50.days.ago)
      allow(FamiliarCheckInWorker).to receive(:perform_at)

      described_class.replan!(user)

      expect(FamiliarCheckInWorker).not_to have_received(:perform_at)
      expect(described_class.due(user)).to be_empty
    end

    it "ignores a plain lore that was never a follow-up" do
      user.lore.create!(kind: :concept, content: "cat is called Fae", severity: 90)

      expect(described_class.due(user)).to be_empty
    end
  end

  describe "firing" do
    it "seeds a turn rather than posting a canned line" do
      lore = followup("the cat is in hospital", check_in_at: 1.hour.ago)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

      expect(described_class.fire!(lore)).to eq(:fired)
      expect(Familiar::CompanionDelivery).to have_received(:deliver_prompt) { |args|
        expect(args[:seed]).to include("the cat is in hospital")
        expect(args[:metadata][:source]).to eq("check_in")
      }
    end

    # They are right here. A scheduled question about last week is an
    # interruption, and the gate MOVES it rather than dropping it.
    it "gets out of the way of a live conversation and comes back later" do
      lore = followup("the cat is in hospital", check_in_at: 1.hour.ago)
      convo.messages.create!(user: user, direction: :outbound, state: :delivered, body: "hey")
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

      expect(described_class.fire!(lore)).to eq(:deferred)
      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
      expect(lore.reload.check_in_at).to be > Time.current
    end

    # Every seeded turn is written as an OUTBOUND message, so Familiar's own
    # briefings and lookout firings must not read as the person speaking.
    it "does not mistake Familiar's own seeded turns for the person speaking" do
      lore = followup("the cat is in hospital", check_in_at: 1.hour.ago)
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "What's on for TODAY...",
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "source" => "today_scheduled" },
      )
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

      expect(described_class.fire!(lore)).to eq(:fired)
    end

    it "closes one that stopped being worth asking about instead of firing it" do
      lore = followup("sorted", check_in_at: 1.hour.ago)
      lore.update!(status: :done)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

      expect(described_class.fire!(lore)).to eq(:closed)
      expect(lore.reload.check_in_at).to be_nil
      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
    end
  end

  describe "one question, asked once" do
    it "does not stack a second job when the re-plan settled on the same moment" do
      Sidekiq::Testing.fake! do
        lore = followup("the cat is in hospital")
        FamiliarCheckInWorker.clear
        described_class.replan!(user)
        placed = lore.reload.check_in_at
        expect(FamiliarCheckInWorker.jobs.size).to eq(1)

        described_class.replan!(user)

        expect(FamiliarCheckInWorker.jobs.size).to eq(1)
        expect(lore.reload.check_in_at).to eq(placed)
      end
    end

    it "queues one for a check-in that was just armed, even though its time didn't move" do
      Sidekiq::Testing.fake! do
        lore = followup("the cat is in hospital", check_in_at: described_class.place(3.days.from_now, user: user))
        FamiliarCheckInWorker.clear

        described_class.replan!(user, armed: [lore])

        expect(FamiliarCheckInWorker.jobs.size).to eq(1)
        expect(lore.reload.check_in_at.to_i).to eq(FamiliarCheckInWorker.jobs.first["at"].to_i)
      end
    end

    it "still queues one when the placement actually moves" do
      Sidekiq::Testing.fake! do
        lore = followup("the cat is in hospital", check_in_at: 1.hour.ago)
        FamiliarCheckInWorker.clear

        described_class.replan!(user)

        expect(FamiliarCheckInWorker.jobs.size).to eq(1)
        expect(lore.reload.check_in_at).to be > Time.current
      end
    end

    # The gate in FamiliarCheckInWorker reads `check_in_at` and then acts on it,
    # so two jobs that popped together are both past it before either clears
    # the column. The clear has to be the claim.
    it "delivers once when two jobs reach it holding the same time" do
      lore = followup("the cat is in hospital", check_in_at: 1.hour.ago)
      second = Lore.find(lore.id)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

      expect(described_class.fire!(lore)).to eq(:fired)
      expect(described_class.fire!(second)).to eq(:duplicate)
      expect(Familiar::CompanionDelivery).to have_received(:deliver_prompt).once
    end
  end

  describe "ignored dies, answered can re-arm" do
    it "does not ask a second time on its own once it has asked" do
      lore = followup("the cat is in hospital", check_in_at: 1.hour.ago)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

      described_class.fire!(lore)

      expect(lore.reload.check_in_at).to be_nil
      expect(lore.reload.checked_in_at).to be_present
      expect(described_class.due(user)).to be_empty
    end

    # "Cat is still in the hospital, doing okay for now" is not a resolution.
    # `checked_in_at` is a last-checked mark, not a seal.
    it "can be armed again after an answer, and keeps the record of the last one" do
      lore = followup("the cat is in hospital", check_in_at: 1.hour.ago)
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
      described_class.fire!(lore)
      first_check = lore.reload.checked_in_at

      lore.update!(check_in_at: 2.days.from_now)

      expect(lore.reload.checked_in_at).to eq(first_check)
      expect(lore.check_in_candidate?).to be(true)
    end
  end
end
