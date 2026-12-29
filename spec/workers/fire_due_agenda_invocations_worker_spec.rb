require "rails_helper"

RSpec.describe FireDueAgendaInvocationsWorker do
  let(:owner)  { create(:user) }
  let(:agenda) { create(:agenda, user: owner) }

  describe "#perform" do
    it "fires a past-due invocation and stamps fired_at (completed_at is user-only)" do
      item = create(:agenda_item, agenda: agenda, kind: :invocation,
        start_at: 1.minute.ago, invocation_expression: "morningRoutine")
      expect(::Arcana).to receive(:invoke).with(
        owner, "morningRoutine", hash_including(:agenda_item),
        hash_including(auth: :agenda),
      )
      described_class.new.perform
      item.reload
      expect(item.fired_at).to be_present
      expect(item.completed_at).to be_nil
    end

    it "skips one already fired, one still ahead, and one already completed" do
      [
        { start_at: 5.minutes.ago, fired_at: 4.minutes.ago },
        { start_at: 5.minutes.from_now },
        { start_at: 1.minute.ago, completed_at: Time.current },
      ].each do |attrs|
        create(:agenda_item, agenda: agenda, kind: :invocation, invocation_expression: "ping", **attrs)
      end
      expect(::Arcana).not_to receive(:invoke)
      described_class.new.perform
    end
    
    it "says a `command:` invocation through Incantation, quoted or not, keeping inner quotes" do
      items = [
        'command:"Remind me to wash dishes"',
        "command:Remind me to take out trash",
        'command:Remind me to "add water to plants"',
      ].map { |expression|
        create(:agenda_item, agenda: agenda, kind: :invocation,
          start_at: 5.minutes.ago, invocation_expression: expression)
      }
      allow(::Incantation).to receive(:speak)
      expect(::Arcana).not_to receive(:invoke)
    
      described_class.new.perform
    
      expect(::Incantation).to have_received(:speak).with(owner, "Remind me to wash dishes")
      expect(::Incantation).to have_received(:speak).with(owner, "Remind me to take out trash")
      expect(::Incantation).to have_received(:speak).with(owner, 'Remind me to "add water to plants"')
      expect(items.map { |item| item.reload.fired_at }).to all(be_present)
      expect(items.map(&:completed_at)).to all(be_nil)
    end
  end

  describe "rolling materialization of missed recurring invocations" do
    let(:user_zone) { ActiveSupport::TimeZone[owner.timezone] }

    it "materializes today's row when the schedule's save-time window has elapsed, then fires it" do
      schedule = nil
      # Save the schedule on May 11 9am — MATERIALIZE_WINDOW (30 hours)
      # has long expired by May 19, so the May 19 occurrence has no row from
      # the after_save hook and would never fire without the worker's backfill.
      Timecop.freeze(user_zone.local(2026, 5, 11, 9, 0, 0)) do
        schedule = create(:agenda_schedule, agenda: agenda, kind: :invocation,
          name: "Focus reminder", start_time: "07:00",
          recurrence: { "freq" => "daily" }, starts_on: Date.current,
          invocation_expression: "focusMode")
        # No row for May 19 exists yet — that's the gap the worker must close.
        expect(schedule.agenda_items.where(start_at: user_zone.local(2026, 5, 19).all_day))
          .to be_empty
      end

      Timecop.freeze(user_zone.local(2026, 5, 19, 7, 0, 30)) do
        allow(::Arcana).to receive(:invoke)

        described_class.new.perform

        today_row = schedule.agenda_items
          .where(start_at: user_zone.local(2026, 5, 19, 7, 0, 0)).first
        expect(today_row).to be_present
        expect(today_row.fired_at).to be_present
        expect(today_row.completed_at).to be_nil
        expect(::Arcana).to have_received(:invoke).with(
          owner, "focusMode", anything, hash_including(auth: :agenda),
        ).at_least(:once)
      end
    end

    it "does not double-create when the schedule already materialized today" do
      Timecop.freeze(user_zone.local(2026, 5, 19, 7, 0, 0)) do
        schedule = create(:agenda_schedule, agenda: agenda, kind: :invocation,
          name: "Focus", start_time: "10:00",
          recurrence: { "freq" => "daily" }, starts_on: Date.current,
          invocation_expression: "focusMode")
        expect { described_class.new.perform }
          .not_to change { schedule.agenda_items.count }
      end
    end

    it "doesn't materialize occurrences whose start time is older than the catchup window" do
      schedule = nil
      Timecop.freeze(user_zone.local(2026, 5, 11, 9, 0, 0)) do
        schedule = create(:agenda_schedule, agenda: agenda, kind: :invocation,
          name: "Old morning", start_time: "07:00",
          recurrence: { "freq" => "daily" }, starts_on: Date.current,
          invocation_expression: "morningRoutine")
      end

      # 10am — May 19 7am is 3 hours stale → no fresh materialization.
      Timecop.freeze(user_zone.local(2026, 5, 19, 10, 0, 0)) do
        allow(::Arcana).to receive(:invoke)
        described_class.new.perform
        today_row_count = schedule.agenda_items
          .where(start_at: user_zone.local(2026, 5, 19).all_day).count
        expect(today_row_count).to eq(0)
      end
    end
  end

  it "leaves a cancelled one alone" do
    create(
      :agenda_item, agenda: agenda, kind: :invocation, start_at: 1.minute.ago,
      invocation_expression: "ping", status: :cancelled
    )
    expect(::Arcana).not_to receive(:invoke)

    described_class.new.perform
  end

  it "goes on to the other series when one can't be drawn" do
    allow(Rails.env).to receive(:production?).and_return(true)
    zone = ActiveSupport::TimeZone[owner.timezone]
    invoked = []
    allow(::Arcana).to receive(:invoke) { |_user, scope, *| invoked << scope.to_s }
    travel_to(zone.local(2026, 5, 19, 9, 1)) do
      broken, _fine = ["broken", "fine"].map { |name|
        create(
          :agenda_schedule, agenda: agenda, kind: :invocation, name: name,
          invocation_expression: name, start_time: "09:00", starts_on: Date.new(2026, 5, 19)
        )
      }
      AgendaItem.delete_all
      broken.update_columns(name: "") # rubocop:disable Rails/SkipsModelValidations

      described_class.new.perform
    end

    expect(invoked).to include("fine")
  end
end
