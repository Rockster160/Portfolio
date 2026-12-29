require "rails_helper"

RSpec.describe SendDueAgendaNotificationsWorker do
  let(:owner)  { create(:user) }
  let(:agenda) { create(:agenda, user: owner) }

  def stub_push
    allow(WebPushNotifications).to receive(:send_to)
  end

  describe "task / event push notifications" do
    it "notifies the owner for a just-due task and marks notified_at" do
      stub_push
      item = create(:agenda_item, agenda: agenda, kind: :task, name: "Walk dog",
        start_at: 1.minute.ago)
      described_class.new.perform
      expect(WebPushNotifications).to have_received(:send_to).with(
        owner, hash_including(title: "Walk dog"), channel: :agenda,
      )
      expect(item.reload.notified_at).to be_present
    end

    it "skips items the user completed already, and items beyond the catchup window" do
      stub_push
      create(:agenda_item, agenda: agenda, kind: :task, start_at: 1.minute.ago,
        completed_at: Time.current)
      create(:agenda_item, agenda: agenda, kind: :task,
        start_at: (described_class::CATCHUP_WINDOW + 5.minutes).ago)
      described_class.new.perform
      expect(WebPushNotifications).not_to have_received(:send_to)
    end

    it "skips items already marked notified_at (broadcast attempt only happens once)" do
      stub_push
      item = create(:agenda_item, agenda: agenda, kind: :task, start_at: 1.minute.ago)
      described_class.new.perform
      described_class.new.perform
      expect(WebPushNotifications).to have_received(:send_to).once
      expect(item.reload.notified_at).to be_present
    end

    it "marks notified_at even when no users were eligible (no retroactive pings)" do
      stub_push
      # Owner mutes all tasks for this agenda.
      AgendaNotificationSetting.create!(user: owner, agenda: agenda,
        notify_task_oneoff: false, notify_task_recurring: false)
      item = create(:agenda_item, agenda: agenda, kind: :task, start_at: 1.minute.ago)
      described_class.new.perform

      expect(WebPushNotifications).not_to have_received(:send_to)
      expect(item.reload.notified_at).to be_present

      # Later, the user changes their mind and turns task notifications back on.
      # The item should STILL be skipped — broadcast was already attempted.
      AgendaNotificationSetting.find_by(user: owner, agenda: agenda).update!(
        notify_task_oneoff: true, notify_task_recurring: true,
      )
      described_class.new.perform
      expect(WebPushNotifications).not_to have_received(:send_to)
    end
  end

  describe "shared agendas (multi-recipient)" do
    let(:other) { create(:user, phone: "5559876543") }

    it "notifies every accessible user, respecting their individual settings" do
      stub_push
      AgendaShare.create!(agenda: agenda, user: other, permission: :viewer)
      # `other` mutes tasks on this agenda.
      AgendaNotificationSetting.create!(user: other, agenda: agenda,
        notify_task_oneoff: false, notify_task_recurring: false)
      item = create(:agenda_item, agenda: agenda, kind: :task, name: "Mine",
        start_at: 1.minute.ago)
      described_class.new.perform

      expect(WebPushNotifications).to have_received(:send_to).with(owner, anything, channel: :agenda)
      expect(WebPushNotifications).not_to have_received(:send_to).with(other, anything, channel: :agenda)
      expect(item.reload.notified_at).to be_present
    end
  end

  describe "recurrence axis" do
    it "notifies a user who only wants one-off events for the one-off, not the recurring one" do
      stub_push
      AgendaNotificationSetting.create!(user: owner, agenda: agenda,
        notify_event_recurring: false)
      sched = create(:agenda_schedule, agenda: agenda, kind: :event,
        start_time: "09:00", duration_minutes: 30,
        recurrence: { "freq" => "daily" }, starts_on: Date.current)
      sched.agenda_items.create!(
        agenda: agenda, kind: :event, name: "Standup",
        start_at: 1.minute.ago, end_at: 1.hour.from_now,
      )
      create(:agenda_item, agenda: agenda, kind: :event, name: "Lunch",
        start_at: 1.minute.ago, end_at: 1.hour.from_now)
      described_class.new.perform
      expect(WebPushNotifications).to have_received(:send_to).once
      expect(WebPushNotifications).to have_received(:send_to).with(owner, hash_including(title: "Lunch"), channel: :agenda)
    end
  end

  describe "invocations" do
    it "are skipped by default (notify_invocation=false out of the box)" do
      stub_push
      create(:agenda_item, agenda: agenda, kind: :invocation, name: "GoodMorning",
        invocation_expression: "goodMorning", start_at: 1.minute.ago)
      described_class.new.perform
      expect(WebPushNotifications).not_to have_received(:send_to)
    end

    it "notify when the user has explicitly opted in" do
      stub_push
      AgendaNotificationSetting.create!(user: owner, agenda: agenda,
        notify_invocation_oneoff: true)
      create(:agenda_item, agenda: agenda, kind: :invocation, name: "GoodMorning",
        invocation_expression: "goodMorning", start_at: 1.minute.ago)
      described_class.new.perform
      expect(WebPushNotifications).to have_received(:send_to).once
    end
  end

  describe "rescheduling re-arms the notification" do
    it "leaves notified_at alone when start_at is moved into the past (no retroactive pings)" do
      item = create(:agenda_item, agenda: agenda, kind: :task,
        start_at: Time.current, notified_at: Time.current)
      item.update!(start_at: 1.day.ago)
      expect(item.reload.notified_at).to be_present
    end

    it "fires a fresh push after the reschedule, at the new start_at" do
      stub_push
      item = create(:agenda_item, agenda: agenda, kind: :task, name: "Walk dog",
        start_at: 2.minutes.ago)
      # First run: fires + marks notified.
      described_class.new.perform
      expect(item.reload.notified_at).to be_present
      # User pushes the task forward to a new "just-due" moment. (Use a tiny
      # window so the worker still considers it due on the next pass.)
      item.update!(start_at: 1.minute.from_now)
      expect(item.reload.notified_at).to be_nil
      # Time advances past the new start_at — worker fires again.
      Timecop.travel(2.minutes.from_now) do
        described_class.new.perform
        expect(WebPushNotifications).to have_received(:send_to).twice
      end
    end
  end

  describe ":agenda_event start / end Arcana firing" do
    let(:workout_agenda) {
      create(:agenda, user: owner, name: "Workout")
    }

    before { stub_push }

    it "fires :agenda_event action::started for an event (not a task) at start_at, with agenda_name" do
      item = create(:agenda_item, agenda: workout_agenda, kind: :event,
        name: "Squats", start_at: 1.minute.ago, end_at: 1.hour.from_now)
      task = create(:agenda_item, agenda: workout_agenda, kind: :task,
        name: "Stretch", start_at: 1.minute.ago)
      allow(::Arcana).to receive(:invoke)

      described_class.new.perform

      expect(::Arcana).to have_received(:invoke).with(
        owner, :agenda_event,
        satisfy { |payload|
          payload.is_a?(AgendaItem) &&
            payload.id == item.id &&
            payload[:action] == :started &&
            payload[:agenda_name] == "Workout"
        }
      )
      expect(::Arcana).not_to have_received(:invoke).with(
        owner, :agenda_event, satisfy { |payload| payload.try(:id) == task.id }
      )
    end

    it "fires :agenda_event action::ended at end_at once, stamping ended_fired_at" do
      item = create(:agenda_item, agenda: workout_agenda, kind: :event,
        name: "Squats", start_at: 1.hour.ago, end_at: 1.minute.ago,
        notified_at: 1.hour.ago) # already started, only end fires now
      already_ended = create(:agenda_item, agenda: workout_agenda, kind: :event,
        name: "Lunges", start_at: 1.hour.ago, end_at: 1.minute.ago,
        notified_at: 1.hour.ago, ended_fired_at: 30.seconds.ago)
      allow(::Arcana).to receive(:invoke)

      described_class.new.perform

      expect(::Arcana).to have_received(:invoke).with(
        owner, :agenda_event,
        satisfy { |payload|
          payload.is_a?(AgendaItem) &&
            payload.id == item.id &&
            payload[:action] == :ended &&
            payload[:agenda_name] == "Workout"
        }
      )
      expect(item.reload.ended_fired_at).to be_present
      expect(::Arcana).not_to have_received(:invoke).with(
        owner, :agenda_event, satisfy { |payload| payload.try(:id) == already_ended.id }
      )
    end

    it "fires both :started AND :ended across two ticks for a short event" do
      Timecop.freeze(Time.utc(2026, 5, 15, 12, 0)) do
        create(:agenda_item, agenda: workout_agenda, kind: :event,
          name: "Quick set", start_at: 30.seconds.ago, end_at: 1.minute.from_now)
        allow(::Arcana).to receive(:invoke)

        described_class.new.perform # tick 1: started only

        expect(::Arcana).to have_received(:invoke).with(
          owner, :agenda_event,
          satisfy { |p| p[:action] == :started }
        ).once
        expect(::Arcana).not_to have_received(:invoke).with(
          owner, :agenda_event,
          satisfy { |p| p[:action] == :ended }
        )
      end

      Timecop.freeze(Time.utc(2026, 5, 15, 12, 5)) do
        described_class.new.perform # tick 2: ended

        expect(::Arcana).to have_received(:invoke).with(
          owner, :agenda_event,
          satisfy { |p| p[:action] == :ended }
        ).once
      end
    end

    # Stamping notified_at on a cancelled row is an update, and that re-fires
    # :agenda_item, which is how a cancelled interview re-armed its drive home.
    it "leaves a cancelled event alone at both ends" do
      starting = create(
        :agenda_item,
        agenda:   workout_agenda,
        kind:     :event,
        name:     "Interview",
        start_at: 1.minute.ago,
        end_at:   1.hour.from_now,
        status:   :cancelled,
      )
      ending = create(
        :agenda_item,
        agenda:      workout_agenda,
        kind:        :event,
        name:        "Call",
        start_at:    1.hour.ago,
        end_at:      1.minute.ago,
        notified_at: 1.hour.ago,
        status:      :cancelled,
      )
      allow(::Arcana).to receive(:invoke)

      described_class.new.perform

      expect(WebPushNotifications).not_to have_received(:send_to)
      expect(::Arcana).not_to have_received(:invoke)
      expect(starting.reload.notified_at).to be_nil
      expect(ending.reload.ended_fired_at).to be_nil
    end
  end

  describe "phantom materialization" do
    it "materializes today's just-due phantom of a recurring task and notifies" do
      stub_push
      # 09:01 MDT (the user's zone) = 15:01 UTC. The schedule's 09:00 start
      # is in MDT, so we have to freeze in UTC to cross that local boundary.
      Timecop.freeze(Time.utc(2026, 5, 15, 15, 1, 0)) do
        sched = create(:agenda_schedule, agenda: agenda, kind: :task,
          name: "Brush teeth", start_time: "09:00",
          recurrence: { "freq" => "daily" }, starts_on: Date.current - 1)
        # Saving already materialized whatever fell inside MATERIALIZE_WINDOW.
        # Clear it so the worker meets the phantom this example is about.
        AgendaItem.where(agenda_schedule_id: sched.id).delete_all
        expect(sched.agenda_items.count).to eq(0)

        described_class.new.perform

        # Materialized a row for today + notified the owner.
        expect(sched.agenda_items.count).to eq(1)
        expect(WebPushNotifications).to have_received(:send_to).with(
          owner, hash_including(title: "Brush teeth"), channel: :agenda,
        )
      end
    end
  end

  # The start-time fire a lookout uses for "tell me when X is due". It is
  # reached through the `incomplete` scope above, so "and only if it isn't done
  # yet" is a property of the trigger rather than a condition anyone writes.
  describe "the agenda_event start fire" do
    let(:attunement) { "agenda_event:action:started name::Shower" }

    def shower(completed_at: nil)
      create(
        :agenda_item,
        agenda:       agenda,
        name:         "Shower",
        kind:         :event,
        start_at:     2.minutes.ago,
        end_at:       28.minutes.from_now,
        completed_at: completed_at,
      )
    end

    before { stub_push }

    it "fires for an item still open, carrying what an attunement matches on" do
      shower
      fired = []
      allow(::Arcana).to receive(:invoke) { |_user, scope, payload| fired << [scope, payload] }

      described_class.new.perform

      _scope, payload = fired.detect { |scope, _| scope == :agenda_event }
      expect(payload).to be_present
      expect(::Arcana::AttunementMatch.call(attunement, "agenda_event", payload.serialize)).to be(true)
    end

    it "stays silent for one already marked complete" do
      shower(completed_at: 1.minute.ago)

      expect(::Arcana).not_to receive(:invoke)

      described_class.new.perform
    end
  end

  describe "when one of them can't be sent" do
    let(:other) { create(:user) }
    let(:sent) { [] }

    before do
      agenda.agenda_shares.create!(user: other, permission: :viewer)
      allow(Rails.env).to receive(:production?).and_return(true)
      allow(Arcana).to receive(:invoke)
      allow(WebPushNotifications).to receive(:send_to) { |person, *|
        raise "unreachable" if person == owner

        sent << person
      }
    end

    it "still tells everyone else as it starts, once", :aggregate_failures do
      item = create(:agenda_item, agenda: agenda, kind: :task, start_at: 1.minute.ago)
      2.times { described_class.new.perform }

      expect(sent).to eq([other])
      expect(item.reload.notified_at).to be_present
    end

    it "still sends everyone else's early reminder" do
      start = 30.minutes.from_now
      item = create(:agenda_item, agenda: agenda, kind: :event, start_at: start, end_at: start + 1.hour)
      item.update_columns(created_at: 1.day.ago) # rubocop:disable Rails/SkipsModelValidations
      [owner, other].each { |person| AgendaReminder.set!(person, item, minutes: 30) }
      described_class.new.perform

      expect(sent).to eq([other])
    end
  end

  it "goes on to the other series when one can't be drawn" do
    allow(Rails.env).to receive(:production?).and_return(true)
    allow(Arcana).to receive(:invoke)
    zone = ActiveSupport::TimeZone[owner.timezone]
    stub_push
    travel_to(zone.local(2026, 5, 19, 9, 1)) do
      broken, _fine = ["Broken", "Fine"].map { |name|
        create(
          :agenda_schedule, agenda: agenda, kind: :task, name: name,
          start_time: "09:00", starts_on: Date.new(2026, 5, 19)
        )
      }
      AgendaItem.delete_all
      broken.update_columns(name: "") # rubocop:disable Rails/SkipsModelValidations

      described_class.new.perform
    end

    expect(WebPushNotifications).to have_received(:send_to).with(
      owner, hash_including(title: "Fine"), channel: :agenda
    )
  end

  it "names an all-day event's own day to someone in another zone" do
    west = create(:user)
    allow(west).to receive(:timezone).and_return("America/Los_Angeles")
    zone = ActiveSupport::TimeZone[owner.timezone]
    item = create(
      :agenda_item, agenda: agenda, kind: :event, all_day: true,
      start_at: zone.local(2027, 1, 6), end_at: zone.local(2027, 1, 7)
    )
    payload = travel_to(zone.local(2027, 1, 5, 12)) {
      described_class.new.build_payload(item, west, due: ["60"])
    }

    expect(payload[:body]).to start_with("Tomorrow")
  end
end
