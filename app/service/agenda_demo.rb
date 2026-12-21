# The account App Review signs in to Agenda with: a family's shared calendar
# and a calendar of their own, with events from a week ago to six weeks out,
# some of them waiting on an answer. Nothing in it is anyone's real data. The
# rest of the family have no email and no phone, so nothing done in the demo
# reaches a real person.
#
# Running it again tops the events up to six weeks from that day and puts back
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

  # A week of the family's life, by weekday (0 is Monday): the hour and
  # minute it starts, how many minutes it runs, and where. `asked:` is who asks
  # Lulu to it, so it waits on Lulu's answer until it's in the past.
  WEEK = [
    { day: 0, at: [16, 30], minutes: 60, name: "Soccer practice", where: "Riverside Park" },
    { day: 1, at: [19, 0], minutes: 15, name: "Take out the trash", kind: :task },
    { day: 2, at: [17, 0], minutes: 45, name: "Mia's piano lesson", where: "Harmony Music" },
    { day: 3, at: [18, 30], minutes: 90, name: "Dinner at Grandma's", asked: "SamPainter" },
    { day: 4, at: [19, 0], minutes: 120, name: "Movie night" },
    { day: 5, at: [9, 0], minutes: 90, name: "Farmers market", where: "Main Street" },
    { day: 6, at: [10, 0], minutes: 60, name: "Pancake breakfast" },
  ].freeze

  # Lulu's own, on the second calendar.
  OWN_WEEK = [
    { day: 1, at: [12, 0], minutes: 60, name: "Lunch with Priya", where: "Corner Cafe" },
    { day: 3, at: [7, 0], minutes: 45, name: "Morning run" },
  ].freeze

  def initialize(password:)
    @password = password
  end

  def refresh!
    @said = []
    zone = ActiveSupport::TimeZone[ZONE]
    suppress {
      lulu = account
      family = FAMILY.map { |name| member(name) }
      calendar = family_calendar(lulu, family)
      own = own_calendar(lulu)
      days.each { |day|
        weekday = day.days_to_week_start
        WEEK.each { |plan| plan_event(calendar, plan, day, zone, lulu) if plan[:day] == weekday }
        OWN_WEEK.each { |plan| plan_event(own, plan, day, zone, nil) if plan[:day] == weekday }
      }
      [calendar, own].each(&:broadcast!)
    }
    @said = ["already applied"] if @said.empty?
    @said
  end

  private

  def days
    today = ActiveSupport::TimeZone[ZONE].today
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

  def plan_event(calendar, plan, day, zone, lulu)
    hour, minute = plan[:at]
    start = zone.local(day.year, day.month, day.day, hour, minute)
    item = calendar.agenda_items.find_or_create_by!(name: plan[:name], start_at: start) { |made|
      made.kind = plan.fetch(:kind, :event)
      made.end_at = start + plan[:minutes].minutes
      made.location = plan[:where]
    }
    @said << "WROTE #{plan[:name]} on #{day.iso8601}" if item.previously_new_record?
    ask(item, plan[:asked], lulu, day) if plan[:asked] && lulu
  end

  # Before today it was answered Going; from today on it waits for Lulu.
  def ask(item, asker_name, lulu, day)
    asker = User.by_username(asker_name).first
    invitation = item.invitations.find_or_create_by!(user: lulu) { |made|
      made.invited_by = asker
      made.status = day < ActiveSupport::TimeZone[ZONE].today ? :accepted : :needs_action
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
