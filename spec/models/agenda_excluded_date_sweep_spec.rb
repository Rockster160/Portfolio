require "rails_helper"

RSpec.describe "Excluded-date sweep" do
  before do
    allow(::AgendaTravelChainSyncWorker).to receive(:perform_async)
    allow(::Arcana).to receive(:invoke)
    allow(::Arcana::Vows).to receive(:add_job)
    allow(::Arcana::Vows).to receive(:update)
  end

  let(:user) { create(:user) }
  let(:agenda) { create(:agenda, user: user) }
  let(:excluded_date) { Date.new(2026, 7, 3) }
  let(:zone) { ActiveSupport::TimeZone["America/Denver"] }
  let(:sched) {
    create(:agenda_schedule,
      agenda:           agenda,
      kind:             :event,
      duration_minutes: 30,
      start_time:       "15:30",
      recurrence:       { "freq" => "weekdays" },
      starts_on:        excluded_date - 30)
  }

  def build_vow(item, offset_seconds:, name:)
    ::Vow.create!(
      user_id:        user.id,
      invoke:         "test-invocation",
      execute_at:     item.start_at + offset_seconds,
      offset_seconds: offset_seconds,
      name:           name,
      source_item_id: item.id,
      data:           {},
    )
  end

  describe "AgendaSchedule#add_excluded_date!" do
    it "cancels a materialized item on the excluded date and releases its pending vows" do
      item = create(:agenda_item,
        agenda:            agenda,
        agenda_schedule:   sched,
        kind:              :event,
        name:              "Occurrence",
        start_at:          zone.local(2026, 7, 3, 15, 30),
        end_at:            zone.local(2026, 7, 3, 16, 0),
        original_start_at: zone.local(2026, 7, 3, 15, 30))
      pending = build_vow(item, offset_seconds: -45.minutes, name: "🌅 Slow fade")
      already_fired = build_vow(item, offset_seconds: -60.minutes, name: "past")
      already_fired.update_columns(started_at: 1.hour.ago)

      sched.add_excluded_date!(excluded_date)

      item.reload
      expect(item.status).to eq("cancelled")
      expect(item.cancelled_at).to be_present
      expect(::Vow.exists?(pending.id)).to be false
      expect(::Vow.exists?(already_fired.id)).to be true
    end

    # A detached row is an explicit modification someone made to that one
    # occurrence, so excluding the PATTERN date doesn't speak for it — it's
    # cancelled through its own paths (handle_cancellation / cancel_occurrence!)
    # instead. Its derived vows therefore survive too: the occurrence is
    # still happening, just not on the schedule's terms.
    it "leaves a detached override alone, vows and all" do
      detached = create(:agenda_item,
        agenda:            agenda,
        agenda_schedule:   sched,
        kind:              :event,
        name:              "Detached override",
        start_at:          zone.local(2026, 7, 3, 15, 30),
        end_at:            zone.local(2026, 7, 3, 16, 0),
        original_start_at: zone.local(2026, 7, 3, 15, 30),
        detached_at:       1.day.ago)
      vow = build_vow(detached, offset_seconds: -300, name: "prestandup")

      sched.add_excluded_date!(excluded_date)

      detached.reload
      expect(detached.status).to eq("confirmed")
      expect(::Vow.exists?(vow.id)).to be true
    end

    it "leaves items on other dates untouched" do
      other_date = zone.local(2026, 7, 6, 15, 30)
      item = create(:agenda_item,
        agenda:            agenda,
        agenda_schedule:   sched,
        kind:              :event,
        start_at:          other_date,
        end_at:            other_date + 30.minutes,
        original_start_at: other_date)
      vow = build_vow(item, offset_seconds: -600, name: "unrelated")

      sched.add_excluded_date!(excluded_date)

      item.reload
      expect(item.status).to eq("confirmed")
      expect(::Vow.exists?(vow.id)).to be true
    end
  end

  describe "AgendaItem status → cancelled" do
    it "releases pending derived vows when status flips independently" do
      item = create(:agenda_item,
        agenda:   agenda,
        kind:     :event,
        start_at: zone.local(2026, 7, 10, 9, 0),
        end_at:   zone.local(2026, 7, 10, 9, 30))
      pending = build_vow(item, offset_seconds: -900, name: "warmup")

      item.update!(status: :cancelled, cancelled_at: Time.current)

      expect(::Vow.exists?(pending.id)).to be false
    end
  end
end
