# == Schema Information
#
# Table name: agenda_items
#
#  id                    :bigint           not null, primary key
#  all_day               :boolean          default(FALSE), not null
#  arrive_early_minutes  :integer          default(0), not null
#  cancelled_at          :datetime
#  color                 :string
#  completed_at          :datetime
#  detached_at           :datetime
#  end_at                :datetime
#  ended_fired_at        :datetime
#  external_etag         :text
#  external_uid          :text
#  external_updated_at   :datetime
#  fired_at              :datetime
#  invocation_expression :text
#  kind                  :integer          not null
#  local_color           :string
#  locally_modified_at   :datetime
#  location              :string
#  metadata              :jsonb            not null
#  name                  :string           not null
#  notes                 :text
#  notified_at           :datetime
#  original_start_at     :datetime
#  start_at              :datetime         not null
#  status                :integer          default("confirmed"), not null
#  travel_by             :string           default("car"), not null
#  travel_nav_address    :string
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  agenda_id             :bigint           not null
#  agenda_schedule_id    :bigint
#  chore_id              :bigint
#  client_mutation_id    :string
#
class AgendaItem < ApplicationRecord
  include Castable, Dispellable, TravelBy

  # Stamps the notifier, the invocation firer and the calendar sync write by
  # themselves.
  dispellable label: ->(item) { item.name },
    ignore: [
      :notified_at,
      :fired_at,
      :ended_fired_at,
      :external_etag,
      :external_updated_at,
      :locally_modified_at,
    ],
    owns:   [:derived_vows]

  KINDS = AgendaSchedule::KINDS
  PHANTOM_ID_RE = /\Ap-(\d+)-(\d{4}-\d{2}-\d{2})\z/

  # How early to be, when nobody has said. The COLUMN default is 0 because it
  # is NOT NULL and every synced row has to land somewhere; this is what a
  # person creating something means by "no answer", and it is 5.
  #
  # Always 5 unless somebody names a different amount of time; the familiar otherwise
  # writes 0 onto anything with no place attached.
  DEFAULT_ARRIVE_EARLY_MINUTES = 5

  attr_accessor :phantom

  enum :kind, { task: 0, event: 1, invocation: 2 }

  # A kind as it arrives in params: the name, or the number a JSON body may send.
  def self.invocation_kind?(kind)
    kind.to_s == kinds[:invocation].to_s || kind.to_s.to_sym == :invocation
  end

  # Mirrors Google's event status vocabulary. `confirmed` is the default
  # everywhere; `tentative` surfaces visually + filters; `cancelled` hides
  # the row from item queries (kept as a soft-delete tombstone so a sync
  # can restore the occurrence if the user un-cancels in Google).
  enum :status, { confirmed: 0, tentative: 1, cancelled: 2 }, default: :confirmed

  belongs_to :agenda
  belongs_to :agenda_schedule, optional: true
  # Set on the all-day event ChoreAgenda keeps for a chore shown on the calendar.
  belongs_to :chore, optional: true
  # Derived Vows — automations whose execute_at is computed
  # from this item's start_at. The FK has `ON DELETE CASCADE` so source
  # destroys clean up automatically at the DB layer; the Rails-level
  # `dependent: :destroy` is here as a safety net for code paths that
  # bypass the cascade (e.g. dependent destroys from above).
  has_many :derived_vows, class_name: "Vow",
    foreign_key: :source_item_id,
    dependent: :destroy,
    inverse_of: :source_item
  # Who's on this event's list, for their own reference. See AgendaGuest.
  has_many :guests, class_name: "AgendaGuest", dependent: :destroy, inverse_of: :agenda_item
  # People asked to come, and their answers. See AgendaInvitation.
  has_many :invitations, class_name: "AgendaInvitation", dependent: :destroy, inverse_of: :agenda_item
  # Each person's own reminder for it. The database drops them with the row.
  has_many :reminders, class_name: "AgendaReminder", dependent: :destroy, inverse_of: :agenda_item

  validates :name, presence: true
  validates :start_at, presence: true
  validate :end_at_after_start_at
  validate :end_at_required_for_event

  before_save :clear_notified_at_on_future_reschedule
  # Ahead of `invitations` going with the row, so its removal can reach everyone asked to it.
  before_destroy :remember_guest_viewers, prepend: true
  before_save :drop_color_of_previous_agenda
  after_update :broadcast_agenda_change!, if: :saved_change_to_agenda_id?
  after_update_commit :propagate_to_derived_vows, if: :times_changed?
  after_update_commit :purge_pending_derived_vows, if: :saved_change_to_status?
  after_commit :invoke_arcana, on: [:create, :update]
  after_commit :invoke_destroyed, on: :destroy, unless: :agenda_gone?
  after_commit :broadcast_agenda_refresh, on: [:create, :update]
  after_commit :broadcast_agenda_removal, on: :destroy, unless: :agenda_gone?
  after_commit :enqueue_travel_chain_sync, on: [:create, :update, :destroy], unless: :agenda_gone?
  # A person's change to a chore's entry is a change to the chore.
  after_update_commit :apply_to_chore, if: -> { chore_id.present? && !::ChoreAgenda.writing? }
  after_destroy_commit :remove_from_chore, if: -> {
    chore_id.present? && !::ChoreAgenda.writing? && !agenda_gone?
  }

  # State filters are mandatory `is:<state>` markers (or the `kind:` filter for
  # type). Bare words like "upcoming" or "today" are treated as ordinary text
  # search across the indexed columns so they don't silently hijack a user's
  # search for an item whose name happens to contain one of those words.
  search_terms(
    :id, :name, :notes, :location,
    kind:      :kind_search,
    is:        :is_search,
    timestamp: :start_at,
    start_at:  :start_at,
    end_at:    :end_at
  )

  scope :completed,     -> { where.not(completed_at: nil) }
  scope :incomplete,    -> { where(completed_at: nil) }
  scope :pending,       -> { incomplete } # back-compat alias
  scope :not_cancelled, -> { where.not(status: :cancelled) }
  # Events auto-disappear once end_at passes — overdue applies to tasks
  # and invocations only. `upcoming`/`past` are kind-aware so events stay
  # "upcoming" while in progress (end_at >= now); tasks/invocations flip to
  # past at start_at because they have no duration.
  scope :overdue,    -> { where.not(kind: :event).incomplete.where(start_at: ...Time.current) }
  scope :upcoming,   -> {
    where(
      "(kind = :event AND COALESCE(end_at, start_at) >= :now) OR (kind <> :event AND start_at >= :now)",
      event: kinds[:event],
      now:   Time.current,
    )
  }
  scope :past, -> {
    where(
      "(kind = :event AND COALESCE(end_at, start_at) < :now) OR (kind <> :event AND start_at < :now)",
      event: kinds[:event],
      now:   Time.current,
    )
  }
  scope :today,      -> { where(start_at: Time.current.all_day) }
  scope :recurring,  -> { where.not(agenda_schedule_id: nil) }
  scope :detached,   -> { where.not(detached_at: nil) }

  # ---- query-syntax scopes (called by ApplicationRecord#query via search_terms) ----
  scope :kind_search, ->(val) {
    enum_value = kinds[val.to_s.downcase] || kinds[val.to_s.downcase.singularize]
    enum_value.present? ? where(kind: enum_value) : none
  }
  # `is:<state>` — single dispatch for all state filters. `is:phantom` returns
  # none because phantoms aren't persisted; Agenda#search inspects the query
  # for `is:phantom` separately to include phantom recurring occurrences.
  scope :is_search, ->(val) {
    case val.to_s.downcase
    when "upcoming"              then upcoming
    when "past"                  then past
    when "today"                 then today
    when "recurring"             then recurring
    when "completed", "complete" then completed
    when "incomplete", "pending" then incomplete
    when "overdue"               then overdue
    when "detached"              then detached
    when "phantom"               then none
    when "task", "tasks"         then where(kind: :task)
    when "event", "events"       then where(kind: :event)
    when "invocation", "invocations"   then where(kind: :invocation)
    else none
    end
  }

  delegate :user, to: :agenda, allow_nil: true

  # Narrows items already in hand through a scope — the search (`query`), the
  # visibility preferences — so recurring occurrences with no row yet are read
  # by the very same SQL as saved rows. The items are laid out as a table named
  # agenda_items with every column, and the scope's WHERE runs against it.
  #
  #   AgendaItem.narrow(items) { |scope| scope.query("is:event -name:lunch") }
  def self.narrow(items)
    return items if items.empty?

    fragment = yield(unscoped).stripped_sql
    return items if fragment.blank?

    kept = unscoped.from(in_hand_table(items)).where(fragment).pluck(:id).to_set
    items.select.with_index { |_item, index| kept.include?(-(index + 1)) }
  end

  # (VALUES ...) AS agenda_items (...), one row per item, keyed by a negative
  # position so saved and unsaved items can't collide.
  def self.in_hand_table(items)
    rows = items.each_with_index.map { |item, index|
      values = columns.map { |column|
        value = (
          if column.name == primary_key
            -(index + 1)
          else
            type_for_attribute(column.name).serialize(item.read_attribute(column.name))
          end
        )
        "CAST(#{connection.quote(value)} AS #{column.sql_type})"
      }
      "(#{values.join(", ")})"
    }
    names = column_names.map { |name| connection.quote_column_name(name) }.join(", ")
    "(VALUES #{rows.join(", ")}) AS #{quoted_table_name} (#{names})"
  end

  # Resolves an id (digits) or a phantom_id ("p-{schedule_id}-{date}")
  # against an Agenda. Returns a persisted AgendaItem, an unsaved phantom,
  # or nil.
  def self.locate(id_or_phantom, agenda:)
    str = id_or_phantom.to_s
    if (match = str.match(PHANTOM_ID_RE))
      resolve_phantom(match[1].to_i, Date.parse(match[2]), agenda: agenda)
    else
      agenda.agenda_items.find_by(id: str)
    end
  end

  # Like .locate but scoped to any agenda the user can access (or only
  # editable ones, with `editable: true`), and to events they've been asked to
  # on a calendar they aren't on, which are never theirs to edit. Returns nil
  # if unreachable.
  def self.locate_for_user(id_or_phantom, user, editable: false)
    scope = editable ? user.editable_agendas : user.accessible_agendas
    str = id_or_phantom.to_s
    if (match = str.match(PHANTOM_ID_RE))
      schedule = AgendaSchedule.where(agenda_id: scope.select(:id)).find_by(id: match[1].to_i)
      return nil unless schedule

      resolve_phantom(schedule.id, Date.parse(match[2]), agenda: schedule.agenda)
    else
      items = editable ? user.editable_agenda_items : user.accessible_agenda_items
      items.find_by(id: str)
    end
  end

  def self.resolve_phantom(schedule_id, date, agenda:)
    schedule = agenda.agenda_schedules.find_by(id: schedule_id)
    return nil if schedule.blank?

    # A date moved here from another day is its own event: only the row that belongs to this date
    # answers for it, wherever that one sits now.
    day = agenda.send(:day_range, date)
    rows = schedule.agenda_items.not_cancelled
    real = rows.find_by(detached_at: nil, start_at: day) || rows.find_by(original_start_at: day)
    return real if real
    return nil unless schedule.matches?(date)

    schedule.build_phantom(date)
  end

  def completed?
    completed_at.present?
  end

  def detached?
    detached_at.present?
  end

  def recurring?
    agenda_schedule_id.present?
  end

  def phantom?
    !!@phantom
  end

  def display_id
    phantom? ? "p-#{agenda_schedule_id}-#{occurrence_date.iso8601}" : id.to_s
  end

  # Effective color resolution, highest priority first:
  #   1. local_color — user's color override (stays local; never sent to
  #      Google on a synced item)
  #   2. color       — for Google items: Google's per-event colorId hex.
  #                    For user items: the user's per-item choice.
  #   3. schedule    — recurring item inherits from its master
  #   4. agenda      — the agenda's color
  #   5. default     — global blue
  def display_color
    local_color.presence ||
      color.presence ||
      agenda_schedule&.display_color ||
      agenda.color.presence ||
      Agenda::DEFAULT_COLOR
  end

  # The color the calendars paint a block in. They color by calendar, so an
  # event's own color stays out of it, except a chore entry's, which carries its
  # calendar's chore color.
  def paint_color
    return color.presence || agenda&.color if chore_id.present?

    agenda&.color
  end

  def occurrence_date
    start_at.in_time_zone(user.timezone).to_date
  end

  # The date of the series it stands for, which is not the day it's on once it has been moved.
  def series_date
    (original_start_at || start_at).in_time_zone(user.timezone).to_date
  end

  # End date of the visible span. For all-day events, Google's `end.date`
  # is exclusive (May 27→May 28 = single day) — we mirror that here by
  # subtracting one second when the row is marked all_day, so
  # `start_date..end_date` is the inclusive range the UI shows on.
  def end_date
    finish = (end_at || start_at).in_time_zone(user.timezone)
    finish -= 1.second if all_day? && end_at.present? && end_at > start_at
    finish.to_date
  end

  # True if this item should render on `date`. Single-day events match the
  # start; multi-day all-day events show on every day they span.
  def visible_on?(date)
    return occurrence_date == date unless all_day?

    (occurrence_date..end_date).cover?(date)
  end

  # An item is crossed out in the UI when:
  #   * The user marked it completed.
  #   * It's an event whose end has passed — events are time-bounded.
  #   * It's an invocation whose firing time has passed.
  # Drives the `.crossed-out` CSS class and the hide-completed filter.
  #
  # Crossed-out ≠ checked. The checkbox renders based on `completed?` only
  # (manual user action); time-passed events / invocations strike through
  # visually but the checkbox stays unchecked until the user clicks it.
  # Tasks NEVER auto-cross-out — they wait on the checkbox.
  def crossed_out_at(now: Time.current)
    return completed_at if completed?
    return end_at if event? && end_at.present? && end_at <= now
    return start_at if invocation? && start_at.present? && start_at <= now

    nil
  end

  def crossed_out?(now: Time.current)
    crossed_out_at(now: now).present?
  end

  # Row-level mirror of `scope :past` — kind-aware, because only events have a
  # duration. An event is over when its END passes; a task or invocation has no
  # span, so it flips at start. Distinct from `crossed_out?`, which is a UI
  # rule that deliberately leaves tasks alone.
  def past?(now: Time.current)
    return (end_at || start_at) < now if event?

    start_at < now
  end

  # Distinct from `completed?` — `fired?` means the firing worker ran the
  # invocation, but the user-facing checkbox stays unchecked. The user can
  # still mark complete (post-fire personal tracking) or pre-mark complete
  # to skip the firing entirely. Stored on AgendaItem because phantoms
  # don't need it (phantoms haven't been materialized yet).
  def fired?
    fired_at.present?
  end

  # The OUTGOING leg, as the two figures anything downstream actually wants:
  # how long the drive home takes, and what time they are through the door.
  #
  # The incoming leg has had `travel["leave_at"]` ready-made since the chain
  # was built, and everything reads it verbatim. The outgoing leg has been
  # computed just as long and was only ever rendered — `presentation_attrs` was
  # the single Ruby-side reader — so "when is she back from yoga?" had no
  # answer anywhere but the screen. These are that answer.
  #
  # `post_arrive_at` is stamped only on a MATERIALIZED row. The schedule mirrors
  # the baseline (`post_travel_seconds` / `post_travel_minutes`) and not the
  # per-date epoch, so a phantom derives it off its own end — the same
  # arithmetic `recurrence.js#buildPhantom` does on the front end. Without that,
  # every occurrence beyond the 30-hour materialize window reads as having no
  # way home, which is most of them.
  # The INCOMING drive in seconds, falling back to the minute figure.
  #
  # Not every writer produces both. The legacy pair — `travel_minutes` +
  # `travel_location`, which is what the travel refresh spell writes — carries no
  # seconds at all, and an item that has only ever been touched by that has a
  # perfectly good drive time that reads as zero: an item created by the familiar can
  # hold `travel_minutes` and nothing else, so asked to set a leave time on it
  # the talent answers that it has no drive time — with the minutes sitting right
  # there.
  def travel_seconds(viewer=nil)
    secs = travel_hash(viewer)["travel_seconds"].to_i
    return secs if secs.positive?

    mins = travel_hash(viewer)["travel_minutes"].to_i
    mins.positive? ? mins * 60 : nil
  end

  def travel_home_seconds(viewer=nil)
    secs = travel_hash(viewer)["post_travel_seconds"].to_i
    secs.positive? ? secs : nil
  end

  def travel_home_minutes
    mins = travel_hash["post_travel_minutes"].to_i
    return mins if mins.positive?

    secs = travel_home_seconds
    secs && (secs / 60.0).ceil
  end

  # The stamped epochs are only as fresh as the last chain write, and nothing
  # on the row says when they were written.
  #
  # A Tuesday event can carry a `leave_at` and `post_arrive_at` from MONDAY -
  # the whole travel hash left behind by a previous placement, roughly a day
  # stale. `travel_seconds` beside them stays right, so the epoch and
  # the drive time next to it described different journeys.
  #
  # It reached two people because every reader formats these through
  # `Familiar::Clock`, which prints a clock time and throws the DATE away: a
  # departure on another day came out as a perfectly ordinary "leave by
  # 2:49pm". Everyone on the item is then told to leave nearly an hour after it
  # started, and only finds out when the Arcana travel notices get it right.
  #
  # So the bound is here, on the model, rather than in any one caller - there
  # are four of them and the two that were named in the report were not all of
  # them. An epoch outside its window is treated as NOT STAMPED, which is a
  # state every reader already handles.
  #
  # Deliberately not a re-derivation from `travel_seconds`. That would couple
  # this to AgendaTravelChain's formula, and a formula change would silently
  # start dropping good epochs; a bound cannot drift. Twelve hours because no
  # journey this plans leaves half a day early, and the real one was 23.
  MAX_TRAVEL_LEAD = 12.hours

  # For `viewer`, whose own drive it is when they were only asked to this (see travel_hash).
  def leave_at(viewer=nil)
    earliest = start_at && (start_at - lead_window(travel_seconds(viewer)))
    in_window(travel_hash(viewer)["leave_at"], from: earliest, to: start_at)
  end

  def home_at(viewer=nil)
    secs = travel_home_seconds(viewer)
    latest = end_at && (end_at + lead_window(secs))
    stamped = in_window(travel_hash(viewer)["post_arrive_at"], from: end_at, to: latest)
    return stamped if stamped

    return nil if secs.nil? || end_at.blank?

    Time.zone.at(end_at.to_i + secs)
  end

  # How far before the event (or after it) a stamped travel epoch may sit and
  # still belong to it. The 12h floor by default, widened to cover the drive
  # itself when it is longer — a genuine cross-day departure, which is exactly
  # what was dropping a real long lead — plus the arrive-early buffer and an
  # hour of slack. A leftover epoch from a prior placement is an unrelated time
  # and still won't land inside this window, so the staleness check the bound
  # exists for is kept.
  def lead_window(drive_seconds)
    secs = drive_seconds.to_i + (arrive_early_minutes.to_i * 60) + 1.hour.to_i
    [MAX_TRAVEL_LEAD.to_i, secs].max
  end

  # nil for anything that cannot belong to this item, so a stale stamp reads as
  # an absent one. An item with no `start_at`/`end_at` to check against has
  # nothing to be wrong about, and keeps whatever it was given.
  def in_window(value, from:, to:)
    epoch = value.to_i
    return nil unless epoch.positive?

    at = Time.zone.at(epoch)
    return at if from.blank? || to.blank?
    return at if at.between?(from, to)

    Rails.logger.warn(
      "[AgendaItem] dropped a travel epoch outside its event: item=#{id} " \
      "at=#{at.iso8601} window=#{from.iso8601}..#{to.iso8601}",
    )
    nil
  end

  # Someone only asked to this gets their own drive, never the owner's (AgendaTravelChain::Guests).
  def travel_hash(viewer=nil)
    return {} unless metadata.is_a?(Hash)

    hash = metadata["travel"]
    if viewer && guest_viewer?(viewer)
      hash = metadata.dig(AgendaTravelChain::Guests::KEY, viewer.id.to_s)
    end
    hash.is_a?(Hash) ? hash : {}
  end

  # Google attendee metadata, hydrated from sync.rb into the JSONB
  # `metadata` column. `attendees` is an array of hashes with stringified
  # keys (default for JSONB reads); `self_response` is the connected
  # user's responseStatus on the event (accepted/tentative/declined/
  # needsAction, or nil when not an invite).
  def attendees
    Array(metadata["attendees"])
  end

  def organizer
    metadata["organizer"].presence
  end

  def self_response
    metadata["self_response"].presence
  end

  def invite?
    attendees.any?
  end

  # Puts each person on the guest list with `status`, or moves them to it when
  # they're already there: a Contact, or a name for someone who isn't one. A phantom is written down first, since guests hang
  # off a real row. Returns the row they're on.
  def set_guests!(people, status:)
    item = phantom? ? materialize! : self
    transaction {
      people.each { |person|
        guest = item.guest_for(person) || item.guests.new(person.is_a?(Contact) ? { contact: person } : { name: person })
        guest.update!(status: status)
      }
    }
    item.guests.reset
    item
  end

  def guest_for(person)
    return guests.find_by(contact: person) if person.is_a?(Contact)

    guests.where(contact_id: nil).find_by("LOWER(name) = ?", person.to_s.downcase)
  end

  def remove_guests!(people)
    return self if phantom?

    people.each { |person| guest_for(person)&.destroy! }
    guests.reset
    self
  end

  # Asks each of `users` to this event, as `by`. A phantom is written down
  # first, since invitations hang off a real row. Someone already asked keeps
  # their answer, and only the newly asked are told. Returns the row.
  def invite!(users, by:)
    item = phantom? ? materialize! : self
    added = transaction {
      Array(users).uniq(&:id).filter_map { |user|
        next if user.id == by&.id || item.invitations.exists?(user_id: user.id)

        item.invitations.create!(user: user, invited_by: by)
      }
    }
    added.each { |invitation| AgendaInvitationNotifyWorker.perform_async(invitation.id, "invited") }
    item.invitations.reset
    item
  end

  # Someone who only saw the event because they were asked is told to drop it.
  def uninvite!(users)
    return self if phantom?

    ids = Array(users).map(&:id)
    leaving = guest_viewer_ids & ids
    invitations.where(user_id: ids).destroy_all
    invitations.reset
    Agenda.signal!(leaving, destroyed_item_ids: [display_id])
    self
  end

  def invitation_for(user)
    return nil if user.nil? || new_record?

    invitations.find { |invitation| invitation.user_id == user.id }
  end

  # Everyone this event is in front of: whoever is on its calendar, and
  # whoever was asked to it.
  def viewers
    User.where(id: agenda.access_users.select(:id)).or(User.where(id: invitations.select(:user_id)))
  end

  # Whether someone sees this event only because they were asked to it. They get
  # the event, its answers, the calendar's name and their own drive, and nothing else
  # about the calendar it's on.
  def guest_viewer?(viewer)
    return false if invitation_for(viewer).nil?

    !agenda.visible_to?(viewer)
  end

  def guest_viewer_ids
    return [] if new_record? || agenda.nil?

    AgendaInvitation.where(agenda_item_id: id).pluck(:user_id) - viewer_ids(agenda)
  end

  # Whether this event is asking people on its own calendar, rather than
  # carrying a guest list that came from Google or a mailed invite.
  def member_invite?
    !new_record? && invitations.any?
  end

  # The attendees, organizer and answer as one person sees them. An event
  # asking people on the calendar is a different question for each of them,
  # so `self` and the answer are worked out for `viewer`; anything else is the
  # guest list it arrived with.
  def attendees_for(viewer)
    return attendees unless member_invite?

    invitations.sort_by { |invitation| invitation.display_name(viewer).downcase }.map { |invitation|
      invitation.serialize(viewer).stringify_keys
    }
  end

  def organizer_for(viewer)
    return organizer unless member_invite?

    asker = invitations.filter_map(&:invited_by).first
    return nil if asker.nil?

    {
      "display_name" => PersonNames.for(asker, viewer: viewer),
      "user_id"      => asker.id,
      "self"         => viewer.present? && viewer.id == asker.id,
    }
  end

  def self_response_for(viewer)
    return self_response unless member_invite?

    invitation_for(viewer)&.response_status
  end

  def needs_response_for?(viewer) = self_response_for(viewer) == "needsAction"

  def declined_for?(viewer) = self_response_for(viewer) == "declined"

  # The guest list as the calendar page and the familiar read it. A phantom has
  # no row for guests to hang off, so it has none.
  def guest_list
    return [] if new_record?

    AgendaGuest.in_list_order(guests.to_a).map(&:serialize)
  end

  # The application this booking is about, for a row that is an interview.
  #
  # In `metadata` rather than in `notes`, because on a synced invite `notes` is
  # the event description and is pushed back to the organizer and every other
  # attendee. See InterviewLink, which puts it there and explains the rest.
  def job_application_id
    metadata.is_a?(Hash) ? metadata["job_application_id"].presence : nil
  end

  def job_application
    id = job_application_id
    owner = agenda&.user
    return nil if id.blank? || owner.nil?

    owner.job_applications.find_by(id: id)
  end

  # The .ics this row was built from - its UID, the organizer's sequence, the
  # mail it arrived in and the address it was sent to. See Emails::InviteSync.
  def invite_details
    hash = metadata["invite"]
    hash.is_a?(Hash) ? hash : {}
  end

  # An invite that reached us as mail rather than through a calendar. It takes
  # the same three answers a synced invite does, but they are only kept here:
  # no API has this event on it, and an answer never sends mail.
  def mail_invite?
    invite_details["uid"].present?
  end

  def needs_response?
    self_response == "needsAction"
  end

  def declined?
    self_response == "declined"
  end

  # Somewhere they travel to: not blank, not a meeting link, phone number or
  # "online" placeholder, and not set to travel by `none` or `call`. The travel chain
  # skips the same rows, so anything scheduling travel automation should ask
  # this first.
  def travelable?
    return false unless travels?

    !::AddressBook.non_travelable?(location)
  end

  def complete!(at: Time.current)
    update!(completed_at: at)
  end

  def uncomplete!
    update!(completed_at: nil)
  end

  def notified?
    notified_at.present?
  end

  def mark_notified!
    return if notified?

    update!(notified_at: Time.current)
  end

  # Cancels a single materialized occurrence of a recurring item: adds
  # its date to the schedule's excluded_dates so it won't regenerate as
  # a phantom, then marks the row cancelled (NOT destroyed) so the
  # historical record + audit trail survives. Views filter cancelled
  # rows out via the `not_cancelled` scope.
  def cancel_occurrence!
    agenda_schedule&.add_excluded_date!(series_date)
    update!(status: :cancelled, cancelled_at: Time.current)
  end

  # Parses the invocation expression on a kind=invocation item. The expression is
  # colon-delimited; quoted segments may contain spaces. Examples:
  #   "goodMorning"                       → ["goodMorning", { agenda_item: ... }]
  #   "notify:tone:soft"                  → ["notify", { tone: "soft", agenda_item: ... }]
  #   'alert:"key with spaces":value'     → ["alert", { :"key with spaces" => "value", agenda_item: ... }]
  # Augments the data with a tie-back so listening tasks can see what fired them.
  # We do our own segmenting here to preserve inner quotes verbatim inside a
  # segment (so `command:Remind me to "add water to plants"` keeps the nested
  # quotes for Incantation to see). Tokenizing::InvokeData.parse handles quoted
  # segments uniformly but unwraps inner quotes the same as outer.
  def parsed_invocation
    return [nil, {}] unless invocation?
    return [nil, {}] if invocation_expression.blank?

    segments = self.class.parse_invocation_segments(invocation_expression.to_s.strip)
    return [nil, {}] if segments.blank?

    scope = segments.shift
    raw_data = (
      if segments.empty?
        {}
      else
        segments.reverse.reduce { |value, key| { key.to_sym => value } }
      end
    )
    raw_data = { data: raw_data } unless raw_data.is_a?(::Hash)

    data = raw_data.merge(
      agenda_item: {
        id:                 id,
        agenda_id:          agenda_id,
        name:               name,
        agenda_schedule_id: agenda_schedule_id,
      }.compact,
    )
    [scope, data]
  end

  # Splits a colon-delimited expression preserving quoted segments. A colon
  # inside `"..."` is treated as data, not a separator. Only the OUTER pair of
  # quotes wrapping an entire segment is stripped — inner quotes are preserved
  # so users can write things like `command:Remind me to "add water to plants"`
  # and have Incantation see the inner quotes verbatim (otherwise Incantation would
  # parse "add water to plants" as a nested list command).
  def self.parse_invocation_segments(str)
    segments = []
    buf = +""
    in_quote = false

    str.each_char { |c|
      if c == '"'
        in_quote = !in_quote
        buf << c
      elsif c == ":" && !in_quote
        segments << buf
        buf = +""
      else
        buf << c
      end
    }
    segments << buf

    segments.map { |seg|
      stripped = seg.strip
      # Outer quotes wrap the WHOLE segment → strip them. Inner quotes stay.
      if stripped.length >= 2 && stripped.start_with?('"') && stripped.end_with?('"')
        stripped[1..-2]
      else
        stripped
      end
    }.reject(&:empty?)
  end

  # Persist a phantom into a real row, optionally with attribute overrides.
  def materialize!(attrs={})
    return self unless phantom?

    @phantom = false
    assign_attributes(attrs) if attrs.present?
    save!
    self
  end

  # All time-shaped attributes serialize as integer epoch seconds (UTC).
  # The server never picks a display timezone — the FE renders in the
  # viewing browser's local zone, and write paths receive the same shape
  # back, so an event the user enters as "4pm browser-local" round-trips
  # without any cross-zone interpretation.
  # `viewer` is who the payload is for: an event asking people on the calendar
  # answers differently for each of them (see attendees_for).
  def serialize(opts={})
    opts = opts.dup
    viewer = opts.delete(:viewer)
    full = super({
      only: [
        :id,
        :agenda_id,
        :agenda_schedule_id,
        :kind,
        :name,
        :notes,
        :location,
        :travel_nav_address,
        :arrive_early_minutes,
        :travel_by,
        :all_day,
        :metadata,
      ],
    }.merge(opts)).merge(
      id:                    display_id,
      metadata:              metadata.to_h.except(AgendaTravelChain::Guests::KEY),
      status:                status,
      color:                 display_color,
      agenda_name:           agenda&.name,
      agenda_color:          paint_color,
      agenda_slug:           agenda&.parameterized_name,
      phantom:               phantom?,
      crossed_out:           crossed_out?,
      recurring:             recurring?,
      detached:              detached?,
      invocation_expression: invocation_expression,
      start_at:              start_at&.to_i,
      end_at:                end_at&.to_i,
      original_start_at:     original_start_at&.to_i,
      completed_at:          completed_at&.to_i,
      fired_at:              fired_at&.to_i,
      detached_at:           detached_at&.to_i,
      cancelled_at:          cancelled_at&.to_i,
      updated_at:            updated_at&.to_i,
      schedule:              agenda_schedule&.serialize_for_edit,
      attendees:             attendees_for(viewer),
      guests:                guest_list,
      organizer:             organizer_for(viewer),
      self_response:         self_response_for(viewer),
      needs_response:        needs_response_for?(viewer),
      declined:              declined_for?(viewer),
      mail_invite:           mail_invite?,
      member_invite:         member_invite?,
      client_mutation_id:    client_mutation_id,
      presentation_attrs:    presentation_attrs(viewer),
    )
    guest_viewer?(viewer) ? full.merge(HIDDEN_FROM_GUESTS) : full
  end

  # What a payload carries instead for someone who isn't on the calendar: not
  # the series behind it, the owner's own guest list and notes to itself, or how
  # the owner gets there. The calendar's id stays out, since they can't open it.
  HIDDEN_FROM_GUESTS = {
    agenda_id:             nil,
    agenda_schedule_id:    nil,
    agenda_slug:           nil,
    recurring:             false,
    detached:              false,
    schedule:              nil,
    guests:                [],
    metadata:              {},
    travel_nav_address:    nil,
    invocation_expression: nil,
  }.freeze
  ATTRS_HIDDEN_FROM_GUESTS = {
    "agenda-schedule-id"    => nil,
    "agenda-id"             => nil,
    "recurring"             => false,
    "detached"              => false,
    "original-start-at"     => nil,
    "nav-address"           => nil,
    "invocation-expression" => nil,
    "schedule"              => nil,
    "guests"                => "[]",
  }.freeze

  def arcana_serialize(additional={})
    serialize.merge(agenda: { id: agenda.id, name: agenda.name }).merge(additional)
  end

  # Canonical data-* payload for an item. Used in two contexts:
  #   * `_data_attrs.html.erb` iterates this hash to emit attributes for
  #     the agenda list (day/week) + calendar (cal_month/cal_week) views.
  #   * `AgendaItem#serialize` includes it under `presentation_attrs` so
  #     `seed_hydrator.js` builds the same attributes from the JS store
  #     without a parallel hardcoded attribute list.
  #
  # Keys are the kebab-case stems (no `data-` prefix). View-context flags
  # like `data-readonly` and the cal_month `data-all-day` override are
  # applied by the partial / hydrator, not here — this hash is pure item
  # data, no caller context.
  def presentation_attrs(viewer=nil)
    travel = travel_hash(viewer)
    full = {
      "item-id"               => display_id,
      "item-url"              => "/agenda_items/#{display_id}",
      "phantom"               => phantom?,
      "recurring"             => recurring?,
      "agenda-schedule-id"    => agenda_schedule_id,
      "detached"              => detached?,
      "kind"                  => kind,
      "status"                => status,
      "color"                 => display_color,
      "agenda-id"             => agenda_id,
      "agenda-name"           => agenda&.name,
      "agenda-color"          => paint_color,
      "inks"                  => AgendaInk.for(paint_color),
      "check-ink"             => AgendaInk.on(display_color),
      "agenda-source"         => agenda&.source,
      "all-day"               => all_day?,
      # Inclusive last-day midnight, anchored in the user's timezone — NOT
      # `to_time` (which lands in Rails' Time.zone, defaulting to UTC) and
      # NOT `end_at.to_i` (which is the exclusive next-day-midnight per
      # Google convention). Using user.timezone keeps the epoch aligned
      # with the day the browser will format it into for any user whose
      # browser shares their tz. Mirrors `optimistic_item.js` (`endAt -
      # 86400` for all-day) and `recurrence.js` for phantom parity.
      "end-date"              => end_date&.in_time_zone(user.timezone)&.beginning_of_day&.to_i,
      "start-at"              => start_at&.to_i,
      "end-at"                => end_at&.to_i,
      # The row's slot in the parent recurrence pattern BEFORE detach —
      # used by the recurring-scope-modal preview to shift the
      # describeRecurrence output against the right anchor weekday/day.
      # Without this, dragging a Sat-landing detached row to Thursday
      # would shift "Sat → Thu" against a `by_day: [fri]` rule and the
      # pattern preview would silently stay on Fridays.
      "original-start-at"     => original_start_at&.to_i,
      "name"                  => name,
      "notes"                 => notes,
      "location"              => location,
      "nav-address"           => travel_nav_address,
      "resolved-address"      => travel["location_address"],
      "arrive-early-minutes"  => arrive_early_minutes.to_i,
      "travel-by"             => travel_by,
      "travel-minutes"        => travel["travel_minutes"].to_i,
      "travel-from-kind"      => travel["travel_from_kind"],
      "travel-from"           => travel["travel_from"],
      "chain-predecessor-id"  => travel["chain_predecessor_id"],
      "chain-successor-id"    => travel["chain_successor_id"],
      "chain-prev-end-epoch"  => travel["chain_prev_end_at"],
      "leave-at-epoch"        => travel["leave_at"],
      "post-travel-to"        => travel["post_travel_to"],
      "post-travel-minutes"   => travel["post_travel_minutes"].to_i,
      "post-arrive-at-epoch"  => travel["post_arrive_at"],
      # JSON-encoded leg breakdown for multi-stop travel rendering. Each
      # entry: `{to, drive_seconds, dwell_seconds}`. Absent when there are
      # no waypoints — a single-drive band is rendered from travel-minutes
      # alone. `from` is omitted from the payload since chain rendering
      # only needs each stop's destination + leg/dwell sizes.
      "before-legs"           => leg_payload(travel["before_legs"]),
      "after-legs"            => leg_payload(travel["after_legs"]),
      "invocation-expression" => invocation_expression,
      "schedule"              => agenda_schedule&.serialize_for_edit&.to_json,
      "attendees"             => attendees_for(viewer).to_json,
      "guests"                => guest_list.to_json,
      "organizer"             => organizer_for(viewer).to_json,
      "self-response"         => self_response_for(viewer),
      "mail-invite"           => mail_invite?,
      "member-invite"         => member_invite?,
    }
    guest_viewer?(viewer) ? full.merge(ATTRS_HIDDEN_FROM_GUESTS) : full
  end

  # Has the day's travel worked out again, for when who is asked to it changes.
  def refresh_travel
    return if start_at.nil? || !event? || all_day? || location.blank?

    AgendaTravelChainSyncWorker.perform_async(user.id, perceived_date_for(start_at).iso8601)
  end

  # Tells every open page showing this event, on the calendar or asked to it.
  def broadcast!(destroyed_item_ids: [])
    agenda.broadcast!(destroyed_item_ids: destroyed_item_ids)
    Agenda.signal!(@remembered_guest_viewers || guest_viewer_ids, destroyed_item_ids: destroyed_item_ids)
  end

  private

  def leg_payload(legs)
    return nil if legs.blank?

    legs.map { |leg|
      {
        "to"            => leg["to"],
        "drive_seconds" => leg["drive_seconds"].to_i,
        "dwell_seconds" => leg["dwell_seconds"].to_i,
      }
    }.to_json
  end

  # Invokes `agenda_item` so spells attuned to it (e.g. the dashboard
  # re-broadcast spell) can react to lifecycle changes. Mirrors
  # the Spell / ActionEvent pattern — passes the record with cast attrs
  # rather than a serialized hash so Ruby's kwargs separation doesn't fire.
  #
  # Invocation-kind items are skipped: they fire their OWN scope via
  # FireDueAgendaInvocationsWorker (or Incantation for `command:` form), and the
  # auto-complete stamp that follows that fire would otherwise emit a
  # second, noisier :agenda_item event for the same row.
  def invoke_arcana
    return if invocation?
    # A chore's entry is redrawn whenever the chore is done; the chore invokes
    # its own scope for that.
    return if chore_id.present?
    # Suppressed mid-sync: GoogleCalendar::Sync fans out one invocation + one
    # broadcast at the tail of a sync rather than per-row. Avoids
    # invocation storms on initial backfill of a busy calendar.
    return if Thread.current[::GoogleCalendar::Sync::SUPPRESS_KEY]
    # Metadata is Arcana-derived (travel time, etc.) — writing it shouldn't
    # invoke agenda_item again and re-run the same spell.
    return if metadata_only_change?

    action = saved_change_to_id? ? :created : :updated
    invoke_for_viewers(action)
  end

  # One invocation per viewer (see Agenda#invocation_viewers), each carrying whose
  # calendar it came off.
  #
  # Those attrs ride in the CAST attrs rather than in `arcana_serialize`,
  # because the payload an attunement is matched against is `serialize` (see
  # ApplicationRecord#serialize, which merges the cast attrs in) and
  # `arcana_serialize` never reaches it. `serialize` is also the FE's payload, and
  # a `username` lookup in there would be an N+1 across every agenda view.
  #
  # Flat keys, to match the `agenda_slug` / `agenda_name` already on the item,
  # so all of these filter the way an attunement already does:
  #
  #   agenda_item:mine:true                  - only my own calendars
  #   agenda_item:owner:Alchemibluum         - or only hers
  #   agenda_item:mine:false                 - only what's shared in to me
  #
  # Everything about WHOSE the item is travels with the event, so a spell decides
  # for itself rather than having the decision made upstream by whichever
  # account happened to own the calendar.
  def invoke_for_viewers(action)
    agenda.invocation_viewers.each { |viewer|
      # `with_arcana_attrs` stashes the attrs ON this record and returns `self`, so
      # every pass of this loop hands out the same object and only the last
      # `mine` survives it. That's safe here and only here: Spell#match_run runs
      # `::Arcana.cast` INLINE, so a viewer's matched spells have all
      # finished before the next viewer's attrs are written over the top.
      #
      # Anything that ever holds this payload past the call - a deferred
      # dispatcher, an enqueued worker taking the record rather than a
      # serialization of it - would read the wrong viewer's `mine`, and would
      # need its own copy rather than this one.
      attrs = { action: action }.merge(agenda.arcana_viewer_attrs(viewer))
      ::Arcana.invoke(viewer, :agenda_item, with_arcana_attrs(attrs))
    }
  end

  # True when this commit reflects either (a) no real attribute change at
  # all — Rails still fires after_commit on no-op `update!` calls — or
  # (b) an Arcana-side metadata write. Either way the :agenda_item invocation
  # would only re-run the same attuned spell with stale-or-identical data;
  # short-circuit instead so the Arcana-side `evt.update!` doesn't recurse
  # back into its own spell.
  def metadata_only_change?
    return true if saved_changes.empty?
    return true if (saved_changes.keys - ["metadata", "updated_at"]).empty? && saved_change_to_metadata?

    false
  end

  def invoke_destroyed
    return if invocation?
    return if chore_id.present?
    return if Thread.current[::GoogleCalendar::Sync::SUPPRESS_KEY]

    # Same reach as create/update: a spell that schedules something off a
    # partner's event needs the removal as much as the addition, or it tears
    # nothing down.
    invoke_for_viewers(:destroyed)
  end

  # Enqueue the travel-chain sync only when something the chain actually
  # cares about has changed — every other update (notes prose, attendees,
  # color, completion) should be a no-op so we don't burn worker capacity
  # or cache misses. Guards layered in order of cheapness.
  CHAIN_RELEVANT_COLUMNS = %w[
    start_at
    end_at
    location
    travel_nav_address
    arrive_early_minutes
    travel_by
    kind
    all_day
    status
  ].freeze

  def apply_to_chore
    ::ChoreAgenda.apply_entry!(self)
  end

  def remove_from_chore
    ::ChoreAgenda.entry_removed!(self)
  end

  def enqueue_travel_chain_sync
    return if Thread.current[::GoogleCalendar::Sync::SUPPRESS_KEY]
    return unless chain_sync_relevant?

    dates = chain_sync_dates
    return if dates.empty?

    dates.each do |date|
      ::AgendaTravelChainSyncWorker.perform_async(user.id, date.iso8601)
    end
  end

  def chain_sync_relevant?
    return false unless user

    # Destroyed event: only matters if it was an event and had a location at
    # destroy-time. metadata_only_change? doesn't apply to destroy.
    if destroyed?
      return event? && location.present?
    end

    # Metadata-only writes are how the chain sync itself updates events —
    # never re-enqueue on those, otherwise the worker recursively re-fires.
    return false if metadata_only_change?

    # Kind must currently BE event, or have just become one. all_day events
    # are excluded — they don't get travel chains.
    return false unless event_after_save?
    return false if all_day? && !saved_change_to_all_day?

    return true if saved_changes.keys.intersect?(CHAIN_RELEVANT_COLUMNS)
    return true if overrides_changed?

    false
  end

  def event_after_save?
    return true if event?

    saved_change_to_kind? && saved_changes["kind"].last == self.class.kinds[:event]
  end

  def overrides_changed?
    return false unless saved_change_to_notes?

    old_n, new_n = saved_changes["notes"]
    ::AgendaTravelChain::OverrideParser.changed?(old_n, new_n)
  end

  # Compute the affected perceived-day(s). For a moved event we want both the
  # old day and the new day so the previous day's chain rebuilds without the
  # event (and the new day's chain rebuilds with it).
  def chain_sync_dates
    out = []
    out << perceived_date_for(start_at) if start_at.present?
    if saved_change_to_start_at? && saved_changes["start_at"].first.present?
      out << perceived_date_for(saved_changes["start_at"].first)
    end
    out.compact.uniq
  end

  def perceived_date_for(timestamp)
    return nil if timestamp.blank?

    zone = ::ActiveSupport::TimeZone[user.timezone] || ::Time.zone
    zone.at(timestamp.to_i).to_date
  end

  def times_changed?
    saved_change_to_start_at? || saved_change_to_end_at?
  end

  # When this item's start_at or end_at moves, every derived Vow
  # follows the edge it was measured from (`source_edge`) - see
  # Vow#follow_source!, which also drops a row the move put in the
  # past. Already-started rows are skipped — their automation has already
  # begun.
  def propagate_to_derived_vows
    derived_vows.not_started.find_each { |vow|
      vow.source_item = self
      vow.follow_source!
    }
  end

  # When an occurrence becomes cancelled — directly via cancel_occurrence!
  # or as fallout from AgendaSchedule#add_excluded_date! sweeping this row
  # — its pending "N minutes before" vows must not fire; the event
  # isn't happening. Sidekiq's VowRunnerWorker is per-user, so we don't
  # touch the queued job; the runner queries vows.ready at
  # execute time and simply won't find the deleted rows.
  def purge_pending_derived_vows
    return unless cancelled?

    ::Dispellable.capture_delete_all(derived_vows.not_started)
  end

  # Fan out a combined broadcast for both the old and new agendas — each
  # recipient only sees agendas they can access (no cross-leak), users in
  # both get one refresh instead of two.
  def broadcast_agenda_change!
    old_id = saved_changes[:agenda_id].first
    old_agenda = Agenda.find_by(id: old_id)
    Agenda.broadcast_changes!([old_agenda, agenda].compact)
    return if old_agenda.nil?

    # Someone who could see the old agenda and can't see the new one would
    # otherwise keep it: their delta only returns items they can still see,
    # so nothing ever says this one left. Told to drop it, like a destroy.
    lost = viewer_ids(old_agenda) - viewer_ids(agenda) - invitations.pluck(:user_id)
    Agenda.broadcast_changes!([old_agenda], destroyed_item_ids: [display_id], only_user_ids: lost) if lost.any?
  end

  def viewer_ids(of_agenda)
    [of_agenda.user_id] + AgendaShare.where(agenda_id: of_agenda.id).pluck(:user_id)
  end

  # Every open Agenda repaints off this one broadcast, so it belongs to the
  # record rather than to whoever wrote it. The familiar adding an event, a dispel
  # putting one back, a script moving one — all of it is news to a page that
  # is already on screen, and none of it went through the controller that
  # used to be the only thing announcing a change. Without this the page
  # caught up only when the tab regained focus and AgendaSync's resume-poll
  # fired, which is why the Agenda looked like it updated when you clicked it.
  #
  # Duplicate announcements are harmless: the client coalesces broadcasts into
  # one debounced delta fetch, and the delta is a diff either way.
  def broadcast_agenda_refresh
    return if Thread.current[::GoogleCalendar::Sync::SUPPRESS_KEY]
    return if metadata_only_change?
    # A move between calendars already fanned out to both sides in one
    # payload — see broadcast_agenda_change!. On create the old value is nil.
    return if saved_changes[:agenda_id]&.first.present?

    broadcast!
  end

  # The delta endpoint is upsert-only, so a destroyed row can only reach an
  # open page as an id to drop. Cancellations are NOT this path — they ride
  # the normal delta as `status: "cancelled"`.
  def broadcast_agenda_removal
    return if Thread.current[::GoogleCalendar::Sync::SUPPRESS_KEY]

    broadcast!(destroyed_item_ids: [display_id])
  end

  def remember_guest_viewers
    @remembered_guest_viewers = guest_viewer_ids
  end

  # The calendar itself is going away, not this one item. Every destroy-time
  # callback here speaks ABOUT an agenda — it broadcasts a removal against it,
  # invokes Arcana for everyone who can see it, resolves the owner through
  # it — and by the time after_commit runs there is no agenda left to speak
  # about. Items swept in through the schedule cascade (agenda → schedules →
  # items) don't even carry a loaded one, so `agenda` is a fresh lookup that
  # finds nothing: removing a Google calendar with recurring events raised
  # DelegationError from `user` and 500'd AFTER the delete had committed.
  #
  # Whoever is watching gets the agenda-level removal; a per-item notification
  # naming a calendar that no longer exists adds nothing.
  def agenda_gone?
    agenda.nil? || agenda.destroyed?
  end

  def clear_notified_at_on_future_reschedule
    return unless will_save_change_to_start_at?
    return if notified_at.nil?
    return if start_at.nil? || start_at <= Time.current

    self.notified_at = nil
  end

  # A new item is stamped with its agenda's color, so after a move that stamp
  # would keep painting it as the agenda it left. Only the stamp goes - a color
  # picked to differ from the old agenda stays with the item.
  def drop_color_of_previous_agenda
    return unless persisted? && will_save_change_to_agenda_id?
    return if color.blank?

    previous = Agenda.find_by(id: agenda_id_in_database)&.color
    self.color = nil if previous.present? && color.casecmp?(previous)
  end

  def end_at_after_start_at
    return if end_at.blank? || start_at.blank?

    errors.add(:end_at, "must be after start_at") if end_at <= start_at
  end

  def end_at_required_for_event
    errors.add(:end_at, "is required for events") if event? && end_at.blank?
  end
end
