require "rails_helper"

RSpec.describe AnchorFeeder do
  let(:user)   { create(:user) }
  let(:agenda) { create(:agenda, user: user, name: "Mine") }

  # Tomorrow: an anchor only ever answers with what is still ahead.
  let(:noon) { Time.current.tomorrow.change(hour: 12, min: 0) }

  def key!(key) = Anchor.create!(user: user, key: key)

  def item!(name, start_at: noon, **attrs)
    create(
      :agenda_item,
      agenda: agenda, name: name, kind: :event,
      start_at: start_at, end_at: start_at + 1.hour, **attrs
    )
  end

  describe "the edges of an item" do
    it "states every upcoming item on agenda:start, by id" do
      one = item!("Interview: Bluestaq")
      two = item!("Dentist", start_at: noon + 2.days)
      anchor = key!("agenda:start")

      described_class.call(user)

      expect(anchor.occurrences.pluck(:identifier, :occurs_at)).to contain_exactly(
        [one.id.to_s, be_within(1.second).of(noon)],
        [two.id.to_s, be_within(1.second).of(noon + 2.days)],
      )
    end

    it "states the end for an ask about afterwards" do
      item = item!("Interview: Bluestaq")
      anchor = key!("agenda:end")

      described_class.call(user)

      expect(anchor.occurrences.first.occurs_at).to be_within(1.second).of(noon + 1.hour)
    end

    it "states a leave time only where a drive is actually known" do
      item!("No drive")
      driving = item!("Practice", start_at: noon + 1.day)
      # An epoch, which is what the travel hash holds (AgendaItem#in_window).
      driving.update!(metadata: { "travel" => { "leave_at" => (noon + 1.day - 23.minutes).to_i } })
      anchor = key!("agenda:leave")

      described_class.call(user)

      expect(anchor.occurrences.pluck(:identifier)).to eq([driving.id.to_s])
      expect(anchor.occurrences.first.occurs_at).to be_within(1.second).of(noon + 1.day - 23.minutes)
    end
  end

  describe "a key named after a class of them" do
    it "matches the item's name" do
      interview = item!("Interview: Bluestaq")
      item!("Dentist")
      anchor = key!("agenda:interview")

      described_class.call(user)

      expect(anchor.occurrences.pluck(:identifier)).to eq([interview.id.to_s])
    end

    it "matches the calendar's name too, for rows named after people" do
      birthdays = create(:agenda, user: user, name: "Birthdays")
      cake = create(
        :agenda_item,
        agenda: birthdays, name: "Emma Jones's Birthday",
        kind: :event, start_at: noon, end_at: noon + 1.hour
      )
      item!("Dentist")
      anchor = key!("agenda:birthdays")

      described_class.call(user)

      expect(anchor.occurrences.pluck(:identifier)).to eq([cake.id.to_s])
    end

    it "reads an underscore in the key as a space" do
      item!("Parent teacher conference")
      anchor = key!("agenda:parent_teacher")

      described_class.call(user)

      expect(anchor.occurrences.count).to eq(1)
    end
  end

  describe "agenda:meeting" do
    let(:invite) {
      {
        "attendees"     => [{ "email" => "pat@example.com" }],
        "self_response" => "needsAction",
      }
    }

    it "takes in every call and every timed event with other people on it, whatever it is called" do
      regroup = item!("ABM & Broker Website Regroup", metadata: invite)
      dinner = item!("Dinner", start_at: noon + 1.day)
      dinner.guests.create!(contact: user.contacts.create!(name: "Carlos"))
      titled = item!("Team meeting", start_at: noon + 2.days)
      phoned = item!("Catch up with Niko", start_at: noon + 5.days, travel_by: "call")
      item!("Focus", start_at: noon + 3.days)
      item!("Declined", start_at: noon + 4.days, metadata: invite.merge("self_response" => "declined"))
      anchor = key!("agenda:meeting")

      described_class.call(user)

      expect(anchor.occurrences.pluck(:identifier)).to contain_exactly(
        regroup.id.to_s,
        dinner.id.to_s,
        titled.id.to_s,
        phoned.id.to_s,
      )
    end
  end

  # A repeat is on the calendar whether or not anybody has touched it yet.
  describe "a recurring occurrence that is still a phantom" do
    def shower!
      create(
        :agenda_schedule,
        agenda: agenda, name: "Shower", kind: :task,
        start_time: "11:00", starts_on: Date.current, recurrence: { "freq" => "daily" }
      )
    end

    it "anchors to one that has never been a row" do
      shower!
      key!("agenda:shower")

      described_class.call(user)

      expect(Anchor.resolve("agenda:shower-15m", user: user)).to be_present
    end

    it "holds the earliest handful rather than the whole horizon" do
      shower!
      anchor = key!("agenda:shower")

      described_class.call(user)

      expect(anchor.occurrences.count).to eq(described_class::KEEP_AHEAD)
    end

    # The identifier has to outlive materialization, or the pass after a phantom
    # becomes a row drops the occurrence anything bound to it was using and adds
    # an identical one under a new name.
    it "keeps the same occurrence once the phantom becomes a row" do
      schedule = shower!
      anchor = key!("agenda:shower")
      described_class.call(user)
      was = anchor.occurrences.order(:occurs_at).first

      date = Date.parse(was.identifier.split(":").last)
      AgendaItem.resolve_phantom(schedule.id, date, agenda: agenda).materialize!
      described_class.call(user)

      expect(anchor.occurrences.order(:occurs_at).first.id).to eq(was.id)
    end
  end

  describe "what it takes away" do
    it "drops one that is no longer happening" do
      item = item!("Interview: Bluestaq")
      anchor = key!("agenda:interview")
      described_class.call(user)

      item.update!(status: :cancelled)
      described_class.call(user)

      expect(anchor.occurrences.reload).to be_empty
    end

    # Marking something done does not move it, and "ten minutes after my
    # interview" has to survive the obvious thing to do when an interview ends.
    it "keeps one that has been ticked off" do
      item = item!("Interview: Bluestaq")
      anchor = key!("agenda:interview")
      described_class.call(user)

      item.update!(completed_at: Time.current)
      described_class.call(user)

      expect(anchor.occurrences.reload.count).to eq(1)
    end

    it "leaves history alone" do
      anchor = key!("agenda:interview")
      anchor.set_occurrence(2.days.ago, identifier: "gone")

      described_class.call(user)

      expect(anchor.occurrences.pluck(:identifier)).to eq(["gone"])
    end

    it "leaves an occurrence nobody identified alone" do
      anchor = key!("agenda:interview")
      anchor.set_occurrence(noon + 3.days)

      described_class.call(user)

      expect(anchor.occurrences.count).to eq(1)
    end

    it "never touches a key fed from somewhere else" do
      sunset = key!("sun:sunset")
      sunset.set_occurrence(noon + 6.hours, identifier: "2026-10-14")

      described_class.call(user)

      expect(sunset.occurrences.count).to eq(1)
    end
  end

  describe "a chore that comes round" do
    # Chores come due for a DAY, so the anchor sits on the chore-day boundary
    # and a nudge says its hour as an offset. 4am local.
    def due_at(date) = ChoreDay.starts_at(date, user)

    def chore!(name, recurrence, **attrs)
      create(:chore, created_by_user: user, name: name, recurrence: recurrence, **attrs)
    end

    it "states a due day on the chore-day boundary rather than a clock time" do
      chore = chore!("Shower", { "freq" => "daily" })
      anchor = key!("chore:shower")

      described_class.call(user)

      today = ChoreDay.current(user)
      expect(anchor.occurrences.find_by(identifier: "#{chore.id}:#{today.iso8601}").occurs_at).to(
        be_within(1.second).of(due_at(today)),
      )
    end

    it "keeps today even once 4am has gone, so a new rule works this morning" do
      chore = chore!("Shower", { "freq" => "daily" })
      anchor = key!("chore:shower")

      today = travel_to(Time.current.in_time_zone(user.timezone).change(hour: 10, min: 0)) {
        described_class.call(user)
        ChoreDay.current(user)
      }

      expect(anchor.occurrences.pluck(:identifier)).to include("#{chore.id}:#{today.iso8601}")
    end

    # The whole point of the domain: 11am on a day the shower is due, resolved
    # from an occurrence whose own moment is already behind us.
    it "resolves this morning's occurrence through a positive offset" do
      chore!("Shower", { "freq" => "daily" })
      key!("chore:shower")

      travel_to(Time.current.in_time_zone(user.timezone).change(hour: 10, min: 0)) {
        described_class.call(user)

        expect(Anchor.resolve("chore:shower+7h", user: user)).to(
          be_within(1.second).of(ChoreDay.starts_at(ChoreDay.current(user), user) + 7.hours),
        )
      }
    end

    # `matches_day?` answers true for every date after an overdue one, which
    # would claim the entire horizon for a chore that comes round twice a week.
    it "states the day a relative chore comes round and not every day after it" do
      chore = chore!("Bins", { "freq" => "relative", "unit" => "day", "interval" => 3 })
      create(:chore_completion, chore: chore, user: user, day_key: ChoreDay.current(user))
      anchor = key!("chore:bins")

      described_class.call(user)

      expect(anchor.occurrences.pluck(:identifier)).to(
        contain_exactly("#{chore.id}:#{(ChoreDay.current(user) + 3).iso8601}"),
      )
    end

    it "finds one by its alias, because that is what gets said out loud" do
      chore = chore!("Evening rinse", { "freq" => "daily" }, aliases: ["shower"])
      anchor = key!("chore:shower")

      described_class.call(user)

      expect(anchor.occurrences.pluck(:identifier)).to include("#{chore.id}:#{ChoreDay.current(user).iso8601}")
    end

    it "leaves an ad-hoc chore alone, since it never comes round" do
      chore!("Tidy the shed", {})
      anchor = key!("chore:shed")

      described_class.call(user)

      expect(anchor.occurrences).to be_empty
    end

    it "holds the earliest handful rather than the whole horizon" do
      chore!("Shower", { "freq" => "daily" })
      anchor = key!("chore:shower")

      described_class.call(user)

      expect(anchor.occurrences.count).to eq(described_class::KEEP_AHEAD)
    end

    it "drops a day once the chore stops coming round on it" do
      chore = chore!("Shower", { "freq" => "daily" })
      anchor = key!("chore:shower")
      described_class.call(user)

      chore.update!(recurrence: { "freq" => "weekly", "days" => [ChoreDay.current(user).wday] })
      described_class.call(user)

      expect(anchor.occurrences.count).to be < described_class::KEEP_AHEAD
    end
  end

  describe "a vow the person made by hand" do
    it "states it on vow:start" do
      vow = Vow.create!(user: user, invoke: "whisper_quiet", execute_at: noon, data: {})
      anchor = key!("vow:start")

      described_class.call(user)

      expect(anchor.occurrences.pluck(:identifier)).to eq([vow.id.to_s])
    end
  end
end
