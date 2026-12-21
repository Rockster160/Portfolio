# The account App Review signs in to Agenda with: a family's shared calendar
# and a calendar of their own, with repeating events that began on different
# days long before today, one-off events months either side of it, and dinners
# waiting on an answer. Nothing in it is anyone's real data. The rest of the
# family have no email and no phone, so nothing done in the demo reaches a real
# person.
#
# Running it again tops the dinners up to six weeks from that day and puts back
# anything missing, the account included if a reviewer deleted it; what's
# there is left as it is. Each line of what it returns says what it did.
class AgendaDemo
  class Refused < StandardError; end

  ZONE = "America/Denver".freeze
  USERNAME = "LuluPainter".freeze
  FAMILY = ["SamPainter", "AlexPainter", "MiaPainter"].freeze
  FAMILY_CALENDAR = "Painter Family".freeze
  # The calendar every account starts with, named for its username.
  OWN_CALENDAR = USERNAME
  DAYS_BACK = 7
  DAYS_AHEAD = 42

  # Repeating events on the family calendar. `since:` is how many days before
  # the first refresh the series began and `until:` how many after it ends,
  # negative for one that is already over. `on:` moves the start back to that
  # weekday, which an every-other-week rule repeats on. A yearly one starts on
  # `date:` instead.
  SERIES = [
    {
      name:    "Take out the trash",
      kind:    :task,
      rule:    { freq: :weekly, by_day: [:tue] },
      at:      [19, 0],
      minutes: 15,
      since:   540,
    },
    {
      name:    "Soccer practice",
      rule:    { freq: :weekly, by_day: [:mon, :wed] },
      at:      [16, 30],
      minutes: 60,
      where:   "Riverside Park",
      since:   110,
      until:   160,
    },
    {
      name:    "Mia's piano lesson",
      rule:    { freq: :weekly, by_day: [:thu] },
      at:      [17, 0],
      minutes: 45,
      where:   "Harmony Music",
      since:   200,
    },
    {
      name:    "Farmers market",
      rule:    { freq: :weekly, by_day: [:sat] },
      at:      [9, 0],
      minutes: 90,
      where:   "Main Street",
      since:   230,
      until:   -50,
    },
    {
      name:    "Pancake breakfast",
      rule:    { freq: :custom, interval: 2, unit: :week },
      at:      [10, 0],
      minutes: 60,
      since:   75,
      on:      :sunday,
    },
    {
      name:    "Movie night",
      rule:    { freq: :monthly, by_set_pos: 1, by_day: [:fri] },
      at:      [19, 0],
      minutes: 120,
      since:   300,
    },
    {
      name:    "Family game night",
      rule:    { freq: :monthly, by_set_pos: -1, by_day: [:fri] },
      at:      [19, 0],
      minutes: 120,
      since:   45,
    },
    { name: "Sam's birthday", rule: { freq: :yearly }, date: [2016, 1, 14] },
    { name: "Grandma's birthday", rule: { freq: :yearly }, date: [1958, 3, 2] },
  ].freeze

  # Lulu's own, on the second calendar.
  OWN_SERIES = [
    {
      name:    "Morning run",
      rule:    { freq: :weekly, by_day: [:mon, :wed, :fri] },
      at:      [7, 0],
      minutes: 45,
      since:   20,
    },
    {
      name:    "Lunch with Priya",
      rule:    { freq: :custom, interval: 3, unit: :week },
      at:      [12, 0],
      minutes: 60,
      where:   "Corner Cafe",
      since:   130,
      on:      :tuesday,
    },
    {
      name:    "Book club",
      rule:    { freq: :monthly, by_set_pos: 2, by_day: [:tue] },
      at:      [19, 0],
      minutes: 90,
      where:   "Library",
      since:   400,
      until:   220,
    },
    {
      name:    "Pay the mortgage",
      kind:    :task,
      rule:    { freq: :monthly, by_month_day: [1] },
      at:      [9, 0],
      minutes: 15,
      since:   700,
    },
  ].freeze

  # Events that happen once, `day:` days from the first refresh. An all-day one
  # runs for `days:`.
  ONE_OFFS = [
    { day: -96, days: 3, name: "Camping at Bear Lake" },
    { day: -61, at: [8, 30], minutes: 60, name: "Vet for Biscuit", where: "Paws Clinic" },
    { day: -40, at: [9, 0], minutes: 60, name: "Dentist - Alex", where: "Bright Smiles" },
    { day: -12, at: [18, 0], minutes: 90, name: "School play", where: "Lincoln Elementary" },
    { day: 9, at: [15, 30], minutes: 30, name: "Parent-teacher conference" },
    { day: 23, at: [11, 0], minutes: 45, name: "Haircut - Mia" },
    { day: 38, days: 4, name: "Ski trip" },
    { day: 57, at: [18, 0], minutes: 90, name: "Piano recital", where: "Harmony Music" },
    { day: 84, days: 5, name: "Spring break" },
    { day: 131, at: [10, 0], minutes: 180, name: "Mia's graduation", where: "Lincoln Elementary" },
  ].freeze

  # Sam asks Lulu to dinner every Thursday, so there is always something waiting
  # on an answer.
  DINNER = { at: [18, 30], minutes: 90, name: "Dinner at Grandma's", asked: "SamPainter" }.freeze
  DINNER_WEEKDAY = 3

  def initialize(password:)
    @password = password
  end

  def refresh!
    @said = []
    suppress {
      lulu = account
      family = FAMILY.map { |name| member(name) }
      calendar = family_calendar(lulu, family)
      own = own_calendar(lulu)
      SERIES.each { |plan| series(calendar, plan) }
      OWN_SERIES.each { |plan| series(own, plan) }
      ONE_OFFS.each { |plan| one_off(calendar, plan) }
      days.each { |day|
        plan_event(calendar, DINNER, day, lulu) if day.days_to_week_start == DINNER_WEEKDAY
      }
      [calendar, own].each(&:broadcast!)
    }
    @said = ["already applied"] if @said.empty?
    @said
  end

  private

  def zone = ActiveSupport::TimeZone[ZONE]
  def today = zone.today

  def days
    (today - DAYS_BACK.days)..(today + DAYS_AHEAD.days)
  end

  def account
    lulu = User.by_username(USERNAME).first
    if lulu.nil?
      lulu = User.create!(username: USERNAME, password: @password, password_confirmation: @password)
      return wrote(lulu, "the #{USERNAME} account")
    end
    raise Refused, "#{USERNAME} belongs to someone else" unless on_demo?(lulu)
    return lulu if lulu.authenticate(@password)

    lulu.update!(password: @password, password_confirmation: @password)
    wrote(lulu, "#{USERNAME}'s password")
  end

  # The others in the family, who sign in as nobody: a password no one knows.
  def member(name)
    user = User.by_username(name).first
    return user if user && on_demo?(user)
    raise Refused, "#{name} belongs to someone else" if user

    password = SecureRandom.hex(16)
    wrote(User.create!(username: name, password: password, password_confirmation: password), name)
  end

  # Someone who owns or is on the family's calendar is the demo's own.
  def on_demo?(user)
    family = Agenda.where(name: FAMILY_CALENDAR)
    family.exists?(user: user) || AgendaShare.exists?(agenda: family, user: user)
  end

  # A deleted demo account hands the calendar to one of the family, so a new
  # one takes it back.
  def family_calendar(lulu, family)
    calendar = Agenda.where(name: FAMILY_CALENDAR, user: [lulu, *family]).order(:id).first
    if calendar.nil?
      calendar = wrote(lulu.agendas.create!(name: FAMILY_CALENDAR, color: "#2E8B57"), FAMILY_CALENDAR)
    elsif calendar.user_id != lulu.id
      calendar.update!(user: lulu)
      calendar.agenda_shares.where(user: lulu).destroy_all
      @said << "WROTE #{FAMILY_CALENDAR} back to #{USERNAME}"
    end
    family.each { |user|
      next if calendar.agenda_shares.exists?(user: user)

      calendar.agenda_shares.create!(user: user, permission: :editor)
      @said << "WROTE #{user.username} on #{FAMILY_CALENDAR}"
    }
    calendar
  end

  def own_calendar(lulu)
    own = lulu.agendas.find_by(name: OWN_CALENDAR)
    return own if own

    wrote(lulu.agendas.create!(name: OWN_CALENDAR, color: "#0160FF"), "the #{OWN_CALENDAR} calendar")
  end

  # A series takes the place of loose copies of itself, which is how the demo
  # first drew its weeks.
  def series(calendar, plan)
    loose = calendar.agenda_items.where(name: plan[:name], agenda_schedule_id: nil)
    if loose.exists?
      @said << "WROTE #{plan[:name]} as a series in place of #{loose.count} single events"
      loose.destroy_all
    end
    return if calendar.agenda_schedules.exists?(name: plan[:name])

    calendar.agenda_schedules.create!(series_attributes(plan))
    @said << "WROTE #{plan[:name]} every #{plan[:rule][:freq]} on #{calendar.name}"
  end

  def series_attributes(plan)
    shape = {
      name:       plan[:name],
      kind:       plan.fetch(:kind, :event),
      recurrence: plan[:rule],
      location:   plan[:where],
    }
    if plan[:date]
      return shape.merge(
        all_day:          true,
        start_time:       "00:00",
        duration_minutes: 1440,
        starts_on:        Date.new(*plan[:date]),
      )
    end

    starts_on = today - plan[:since].days
    if plan[:on] && !starts_on.public_send(:"#{plan[:on]}?")
      starts_on = starts_on.prev_occurring(plan[:on])
    end
    shape.merge(
      start_time:       plan[:at].map { |part| part.to_s.rjust(2, "0") }.join(":"),
      duration_minutes: plan[:minutes],
      starts_on:        starts_on,
      until_on:         (today + plan[:until].days if plan[:until]),
    )
  end

  def one_off(calendar, plan)
    return if calendar.agenda_items.exists?(name: plan[:name])

    day = today + plan[:day].days
    start = zone.local(day.year, day.month, day.day, *plan[:at])
    # An all-day event ends at the midnight after its last day.
    ends = plan[:days] ? start + plan[:days].days : start + plan[:minutes].minutes
    calendar.agenda_items.create!(
      name:     plan[:name],
      kind:     :event,
      location: plan[:where],
      all_day:  plan[:days].present?,
      start_at: start,
      end_at:   ends,
    )
    @said << "WROTE #{plan[:name]} on #{day.iso8601}"
  end

  def plan_event(calendar, plan, day, lulu)
    start = zone.local(day.year, day.month, day.day, *plan[:at])
    item = calendar.agenda_items.find_or_create_by!(name: plan[:name], start_at: start) { |made|
      made.kind = plan.fetch(:kind, :event)
      made.end_at = start + plan[:minutes].minutes
      made.location = plan[:where]
    }
    @said << "WROTE #{plan[:name]} on #{day.iso8601}" if item.previously_new_record?
    ask(item, plan[:asked], lulu, day)
  end

  # Before today it was answered Going; from today on it waits for Lulu.
  def ask(item, asker_name, lulu, day)
    asker = User.by_username(asker_name).first
    invitation = item.invitations.find_or_create_by!(user: lulu) { |made|
      made.invited_by = asker
      made.status = day < today ? :accepted : :needs_action
    }
    return unless invitation.previously_new_record?

    @said << "WROTE #{USERNAME} asked to #{item.name} on #{day.iso8601}"
  end

  def wrote(record, label)
    @said << "WROTE #{label}"
    record
  end

  # The demo's events are made in bulk: no automations for each one, no
  # travel-time lookups, and one refresh of each calendar at the end.
  def suppress
    key = ::GoogleCalendar::Sync::SUPPRESS_KEY
    previous = Thread.current[key]
    Thread.current[key] = true
    yield
  ensure
    Thread.current[key] = previous
  end
end
