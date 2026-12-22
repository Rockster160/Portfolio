# == Schema Information
#
# Table name: chores
#
#  id                       :bigint           not null, primary key
#  aliases                  :jsonb            not null
#  archived_at              :datetime
#  dismissed_until          :date
#  escalate_after_days      :integer
#  escalate_to              :integer
#  hot_eligibility          :integer          default("when_available"), not null
#  icon                     :text
#  marked_due_at            :datetime
#  name                     :text             not null
#  notes                    :text
#  notes_template           :text
#  one_off                  :boolean          default(FALSE), not null
#  priority                 :integer          default("normal"), not null
#  priority_bump            :integer
#  priority_bumped_at       :datetime
#  recurrence               :jsonb
#  reward_pebbles           :integer          default(0), not null
#  sharing_mode             :integer          default("personal"), not null
#  short_name               :text
#  show_on_agenda           :boolean          default(FALSE), not null
#  show_on_today_view       :integer          default("when_scheduled"), not null
#  skip_if_done_within_days :integer
#  sort_order               :integer
#  starts_on                :date
#  tags                     :text             default([]), not null, is an Array
#  target_count             :integer          default(1), not null
#  threshold_seconds        :integer
#  who_did_it               :jsonb            not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  assigned_to_user_id      :bigint
#  chore_household_id       :bigint           not null
#  created_by_user_id       :bigint           not null
#  parent_chore_id          :bigint
#
class Chore < ApplicationRecord
  # GroupTaggable: the groups (tags) a chore belongs to, and so which hearths show
  # it — `tagged`, `tag_names`, and write-time normalization of the `tags` array.
  include Castable, Orderable, GroupTaggable, Dispellable

  # A hot pick is the daily draw's, a streak is counted from completions and a
  # calendar entry is drawn from its schedule, so all three go with the chore;
  # anything else pointing at one (a completion, a
  # credit button, a pin to the dailies) stops a dispel from deleting it.
  # Reordering renumbers its neighbors.
  dispellable label: ->(chore) { "#{chore.name} chore" },
    ignore: [:sort_order],
    owns:   [:chore_hot_picks, :chore_streaks, :agenda_items]

  orderable_by(sort_order: :asc)
  orderable_scope ->(chore) { Chore.where(chore_household_id: chore.chore_household_id) }

  # Lifecycle invocations — fan out to Arcana so spells can react
  # to chore creation, edits, and archival. Attunements use the standard
  # Tokenizing syntax against the invocation data, e.g.
  #   `chore action:archived name:Vitamins`.
  # ChoreCompletion invokes its own `chore_completion` scope separately
  # (one per tap / undo) so completion-focused spells don't have to wade
  # through every chore edit.
  after_create_commit  :invoke_created
  after_update_commit  :invoke_updated
  after_destroy_commit :invoke_destroyed
  before_validation :default_chore_household_from_creator, on: :create
  # Every persisted change fans out a Monitor broadcast so every open
  # client refreshes — Arcana-created chores, console scripts, and the
  # controller path all reach the same fanout without each call site
  # having to remember it.
  after_commit :broadcast_chore_change, on: [:create, :update, :destroy]
  # A chore coming due, getting archived, being renamed or created all change
  # what the "Chores" list should say. Enqueued rather than run inline — the
  # reconcile walks every chore the household can see.
  after_commit :sync_chore_list, on: [:create, :update, :destroy]
  # Its entry on the calendar follows the same changes. A destroy takes the
  # entries with it, so only a chore that is, or just stopped being, on the
  # calendar has anything to move.
  after_commit :sync_agenda, on: [:create, :update], if: -> {
    show_on_agenda? || saved_change_to_show_on_agenda?
  }

  WEEKDAY_KEYS = AgendaSchedule::WEEKDAY_KEYS
  FREQUENCIES = [:never, :daily, :weekdays, :weekly, :monthly, :yearly, :custom, :relative, :after_chore].freeze
  ANCHOR_CHAIN_MAX_DEPTH = 32
  CUSTOM_UNITS = [:day, :week, :month].freeze
  RELATIVE_UNITS = CUSTOM_UNITS
  # `:after_chore` reuses :day/:week/:month and additionally allows
  # interval 0 (same chore-day) — "Fold Laundry surfaces the moment
  # Laundry is done".
  AFTER_CHORE_UNITS = CUSTOM_UNITS

  # Sentinel values for `threshold_seconds`:
  #   nil / 0           — no cooldown
  #   > 0               — fixed-duration cooldown in seconds
  #   THRESHOLD_DAY_RESET (-1) — cooldown clears at the next ChoreDay
  #                              boundary (4am). Designed to be expandable:
  #                              add new sentinels below 0 if more "calendar"
  #                              cooldowns are needed (week-reset, month-reset).
  THRESHOLD_DAY_RESET = -1

  # show_on_today_view enum — controls when an item appears on the Today
  # tab (Today section if due_today, Scheduled section otherwise). The
  # Dailies section is gated separately by the user's ChoreDaily pin and
  # is unaffected by this field.
  #   :always                       — always shown (even without a schedule)
  #   :when_scheduled (default)     — only on scheduled days (carryover allowed)
  #   :when_available               — whenever cooldown has elapsed
  #   :when_scheduled_and_available — scheduled OR cooldown elapsed (union;
  #                                    named "and" for the button label
  #                                    "Scheduled or Available")
  #   :never                        — never (Grid view only)
  enum :show_on_today_view, {
    always:                       0,
    when_scheduled:               1,
    when_available:               2,
    when_scheduled_and_available: 3,
    never:                        4,
  }, default: :when_scheduled, prefix: :today

  # Cooldown scope:
  #   :personal   — every user's cooldown is their own
  #   :household  — one paid tap puts the whole household on cooldown
  enum :sharing_mode, {
    personal:  0,
    household: 1,
  }, default: :personal, prefix: :share

  # How urgent this chore is. Three things read it:
  #   * Today / Scheduled ordering — sorts above the section's existing
  #     due-date order, so a critical item is never buried.
  #   * Hot Pick selection weight (ChoreDailyResetWorker::PRIORITY_WEIGHT)
  #     — :none scores zero and drops out of the pool entirely.
  #   * The card's bottom-left flag, shown for :critical / :high only.
  # Values descend deliberately: `ORDER BY priority DESC` is the sort.
  #
  # Every one of those reads `effective_priority`, never this column alone:
  # a bump or an escalation below can only raise it.
  PRIORITY_LEVELS = {
    critical: 4,
    high:     3,
    normal:   2,
    low:      1,
    none:     0,
  }.freeze
  enum :priority, PRIORITY_LEVELS, default: :normal, prefix: :priority

  # A temporary priority, held until the chore is next completed and then
  # ignored (see `bump_active?`). `priority_bumped_at` is what "next" is
  # measured from, so taking a completion back puts the bump back with it.
  enum :priority_bump, PRIORITY_LEVELS, prefix: :bumped

  # Rises to `escalate_to` once the chore has been outstanding for
  # `escalate_after_days` days, and drops back the moment it's done.
  enum :escalate_to, PRIORITY_LEVELS, prefix: :escalates_to

  # Whether this chore can become a Hot Pick:
  #   :when_available — eligible whenever the worker's normal rules permit
  #                     (current behaviour: unscheduled, due-today, or overdue)
  #   :when_scheduled — only eligible on a day it's actually scheduled / overdue
  #                     (i.e. unscheduled chores never become Hot Picks)
  #   :never          — never eligible, no matter what
  enum :hot_eligibility, {
    when_available: 0,
    when_scheduled: 1,
    never:          2,
  }, default: :when_available, prefix: :hot

  belongs_to :chore_household
  belongs_to :created_by_user, class_name: "User"
  belongs_to :assigned_to_user, class_name: "User", optional: true
  # Sub-chores: a SubChore is a Chore with `parent_chore_id` set —
  # everything else inherits Chore's behaviour, but its completions
  # credit the parent (see ChoreCompleter). Single level only:
  # validation below forbids a sub-chore from itself being a parent.
  belongs_to :parent_chore, class_name: "Chore", optional: true
  has_many :sub_chores,
    -> { where(archived_at: nil) },
    class_name:  "Chore",
    foreign_key: :parent_chore_id,
    inverse_of:  :parent_chore,
    dependent:   :destroy
  # Sub-chore taps now record `chore_id = self.id` directly (with
  # `parent_chore_id` denormalized for parent-aggregate queries), so a
  # sub-chore's `chore_completions` IS the complete history.
  has_many :chore_completions, dependent: :destroy
  # Every completion under this chore acting as a PARENT — i.e. the
  # completion's `chore_id` is one of this chore's sub-chores.
  has_many :sub_chore_completions,
    class_name:  "ChoreCompletion",
    foreign_key: :parent_chore_id,
    inverse_of:  :parent_chore,
    dependent:   :nullify
  has_many :chore_hot_picks, dependent: :destroy
  has_many :chore_streaks, dependent: :destroy
  has_many :chore_dailies, dependent: :destroy
  # The all-day events ChoreAgenda keeps on the calendar for it.
  has_many :agenda_items, dependent: :destroy

  # Query syntax accepted by ApplicationRecord.query_by_node — same shape
  # as chore_completion (see there for examples). Bare keywords match
  # name / short_name / notes / notes_template / icon.
  search_terms :name, :short_name, :notes, :notes_template, :icon,
    reward:      :reward_pebbles,
    archived_at: :archived_at,
    created_at:  :created_at,
    updated_at:  :updated_at,
    group:       :in_group,
    assignee:    :assigned_to_named

  validates :name, presence: true
  validates :reward_pebbles, numericality: { greater_than_or_equal_to: 0 }
  validates :target_count, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: 99 }
  validates :threshold_seconds, numericality: { only_integer: true }, allow_nil: true
  validate :threshold_seconds_is_valid_sentinel_or_positive
  validate :anchor_chore_is_valid
  validate :sub_chore_constraints
  validates :escalate_after_days, :skip_if_done_within_days,
    numericality: { only_integer: true, greater_than_or_equal_to: 1 }, allow_nil: true

  # Cascade archive: archiving a parent archives every live sub-chore in
  # one shot so the user doesn't see orphan sub-chores after archive.
  # `update_all` skips callbacks — sub-chores shouldn't fan out
  # their own :archived invocations as a side effect of the parent's
  # archive — but DOES bump updated_at so /chores/sync picks them up.
  # Inside the save rather than after its commit, so a dispel of the archive
  # has the sub-chores written down too and brings them back with it.
  after_update :cascade_archive_to_sub_chores, if: :saved_change_to_archived_at?

  def assigned? = assigned_to_user_id.present?

  # Coerce a free-form priority word (what the familiar hears a person say) to a
  # valid enum key, or nil when it isn't one. Deliberately NOT falling
  # back to :normal — a caller passing "urgent" should be told it didn't
  # land, not have the chore quietly come out at the default.
  def self.priority_key(value)
    key = value.to_s.strip.downcase
    key if priorities.key?(key)
  end

  # Grid visibility for a user. Assignment is a separate dimension from
  # sharing mode:
  #   personal  + assigned    — only the assignee can see at all
  #   household + assigned    — everyone can see (on Grid); Today is
  #                             filtered to the assignee elsewhere
  #   personal/household + no assignee — everyone in the share group sees it
  def visible_to?(user)
    return true unless assigned?
    return true if share_household?

    assigned_to_user_id == user.id
  end

  # Whose cooldown timer fires for this chore:
  #   :household — every user in the chore's household
  #   :personal/:assigned — just the viewing user
  def cooldown_scope_user_ids(viewer)
    return [viewer.id] unless share_household?

    User.where(chore_household_id: chore_household_id).pluck(:id)
  end

  scope :active, -> { where(archived_at: nil) }
  scope :recurring, -> { where("recurrence IS NOT NULL AND recurrence != '{}'::jsonb") }
  scope :one_offs, -> { where(one_off: true) }
  scope :persistent, -> { where(one_off: false) }
  scope :sub_chores, -> { where.not(parent_chore_id: nil) }
  scope :top_level, -> { where(parent_chore_id: nil) }
  # `:after_chore` followers anchored to any of `anchor_ids`. The anchor
  # lives in the recurrence jsonb rather than a column, so this is a `->>`
  # text compare — a numeric and a stringified id both normalize to text.
  scope :following, ->(anchor_ids) {
    ids = Array(anchor_ids).compact.map { |i| i.to_i.to_s }
    next none if ids.empty?

    where("recurrence->>'freq' = 'after_chore' AND recurrence->>'anchor_chore_id' IN (?)", ids)
  }
  # Assignment narrows visibility only when the chore's cooldown is
  # personal. household-cooldown chores stay grid-visible to every
  # household member; the Today gate runs in the serializer.
  scope :visible_to_user, ->(user_id) {
    where(
      "assigned_to_user_id IS NULL OR sharing_mode = ? OR assigned_to_user_id = ?",
      sharing_modes[:household], user_id
    )
  }

  # The search terms `group:home` and `assignee:<username>`. Written so the
  # search's paren-reducer leaves them whole: it unwraps any `(word)`, which
  # would turn `LOWER(t)` into `LOWERt`.
  scope :in_group, ->(name) {
    where("EXISTS (SELECT 1 FROM unnest(chores.tags) AS tag WHERE tag ILIKE ?)", name.to_s)
  }
  scope :assigned_to_named, ->(username) {
    where("chores.assigned_to_user_id IN (SELECT users.id FROM users WHERE users.username ILIKE ?)", username.to_s)
  }

  # What a hearth's hidden filter keeps off (Conversation#hidden_chore_filter).
  # Each top-level term hides on its own, so `"Puppy Fed" group:home` hides both;
  # parentheses join terms into one, so `(group:pet Fae)` hides only the pet
  # chores matching Fae. Plain words in a row are one name, so `Puppy Fed` hides
  # Puppy Fed rather than everything with "puppy" or "fed" in it.
  scope :hearth_hidden, ->(filter) {
    terms = hearth_hidden_terms(filter)
    next none if terms.empty?

    terms.map { |term| query(term) }.reduce(:or)
  }

  # The top-level terms of a hidden filter, with a NOT kept on the term it
  # negates, a spelled-out OR dropped since the terms are alternatives anyway,
  # and a run of plain words quoted into the one name it spells.
  def self.hearth_hidden_terms(filter)
    terms = []
    negation = nil
    words = []
    flush = -> {
      next if words.empty?

      phrase = words.many? ? "\"#{words.join(" ")}\"" : words.first
      terms << [negation, phrase].compact.join(" ")
      negation = nil
      words = []
    }

    ::Tokenizer.split(filter.to_s).each do |token|
      word = token.upcase
      if word.in?(%w[OR AND])
        flush.call
        next
      end

      if word.in?(%w[NOT ! -])
        flush.call
        negation = token
        next
      end

      if token.match?(HEARTH_HIDDEN_PLAIN_WORD)
        words << token
        next
      end

      flush.call
      terms << [negation, token].compact.join(" ")
      negation = nil
    end
    flush.call
    terms
  end

  # A bare word: no field, operator, quote or bracket - the pieces of a name.
  HEARTH_HIDDEN_PLAIN_WORD = /\A[^\s:"'()<>=!~-][^\s:"()<>=~]*\z/

  def archived? = archived_at.present?

  # Convenience predicate — keep callers from sprinkling
  # `parent_chore_id.present?` everywhere.
  def sub_chore? = parent_chore_id.present?

  # How far out each of the three waves-off reaches. `day` is the chore-day
  # itself, so the 4am rollover is what brings it back; the other two are the
  # same gesture held longer, which is the whole difference between them.
  DISMISS_SPANS = { day: 0, week: 7, month: nil }.freeze

  # Waved off right now. `dismissed_until` is INCLUSIVE - a chore skipped for
  # the day carries today's chore-day, and today is the day it isn't being
  # asked about.
  def dismissed?(user=nil, at: Time.current)
    dismissed_until.present? && ::ChoreDay.current(user, at: at) <= dismissed_until
  end

  # The date a wave-off of this length lands on, from the chore-day it is made
  # in. A month is calendar arithmetic rather than 30 days, so "not this month"
  # said on the 31st doesn't quietly become five weeks.
  def self.dismissed_until_for(span, user=nil, at: Time.current)
    day  = ::ChoreDay.current(user, at: at)
    days = DISMISS_SPANS.fetch(span.to_s.to_sym) { raise ArgumentError, "unknown dismiss span #{span}" }
    days.nil? ? day + 1.month : day + days
  end

  # The chore THIS PERSON actually does, when this one has been split into
  # per-person sub-chores.
  #
  # A container isn't a thing anybody does. A "Teeth" chore holding one per
  # person is a family, and a completion written against the family
  # credits neither of them: a parent's card counts `chore_id OR
  # parent_chore_id`, a leaf's counts `chore_id` alone (see
  # ChoreSerializerContext), so the leaf still reads as not done. Splitting a
  # chore in two therefore silently broke every automation that had been
  # completing it by name — the row landed on the container, which is usually
  # `show_on_today_view: never` and so not even on screen to look wrong.
  #
  # Deliberately narrow: exactly ONE sub-chore assigned to this person, and
  # nothing else. A parent whose children are per-item rather than per-person
  # (Supplements → Focus, Cymbalta) either assigns them to nobody or assigns
  # SEVERAL of them to the same person, and guessing which of those was meant
  # is how you log the wrong medication. One unambiguous sub or no redirect.
  #
  # Used for a write made on somebody's behalf from a NAME, and for a tap on a
  # container — the card in the Hot strip or the grid is the only place a
  # split-up chore appears, so tapping it means "I did my half of this", not
  # "write a completion against the family that credits neither of us".
  def completion_leaf_for(user)
    return self if user.nil? || sub_chore?

    mine = sub_chores.select { |sub| sub.assigned_to_user_id == user.id }
    mine.one? ? mine.first : self
  end

  # The chore a doing of this one is credited to once `user` is named as the
  # one who did it. One person's half of a split chore becomes the named
  # person's own half when they have one. Any other sub-chore - one item of
  # several under a heading - is the chore that got done whoever did it, and
  # its heading is never credited in its place.
  def credited_leaf_for(user)
    return completion_leaf_for(user) unless sub_chore?

    theirs = parent_chore.completion_leaf_for(user)
    return self if theirs == parent_chore

    parent_chore.completion_leaf_for(assigned_to_user) == self ? theirs : self
  end

  # User-stamped "this needs to get done" flag. While set, the chore
  # appears on Today (if stamped during the current chore-day) or in
  # the Scheduled/overdue section (if stamped on a prior chore-day).
  # Any ChoreCompletion clears the stamp — see ChoreCompletion's
  # after-create callback.
  def marked_due? = marked_due_at.present?

  def aliases_array
    Array(aliases).map(&:to_s)
  end

  def display_short_name
    short_name.presence || name
  end

  def reward_label
    "#{reward_pebbles}p"
  end

  # The first web address in the notes, which the card offers as a button so the
  # notes themselves never have to be opened to follow it. Trailing punctuation
  # is the sentence the URL sat in, not part of the address.
  def link_url
    notes.to_s[%r{https?://[^\s<>"]+}]&.sub(/[.,;:!?)\]]+\z/, "")
  end

  def recurrence_data
    (recurrence || {}).with_indifferent_access
  end

  def freq
    (recurrence_data[:freq].to_s.presence || :never).to_sym
  end

  def scheduled?
    freq != :never
  end

  # A single task carrying a recurrence: the schedule re-surfaces it onto
  # Today each matching day until it's completed once, after which it
  # archives like any completed one-off. Distinguished from a plain
  # recurring chore (which never finishes) and a plain one-off (no
  # schedule at all).
  def scheduled_one_off?
    one_off? && scheduled?
  end

  def relative?
    freq == :relative
  end

  def after_chore?
    freq == :after_chore
  end

  # The id of the chore this one follows (via :after_chore freq).
  # Stored in the recurrence JSON to avoid a dedicated column for a
  # field that's only meaningful for one freq type.
  def anchor_chore_id
    raw = recurrence_data[:anchor_chore_id]
    Integer(raw, exception: false) if raw.present?
  end

  # Lazy lookup. Use ChoreSerializerContext for bulk paths — this is
  # the fallback for single-record calls (specs, ad-hoc usage).
  def anchor_chore
    @anchor_chore ||= Chore.find_by(id: anchor_chore_id) if anchor_chore_id.present?
  end

  def last_completion_for(user)
    chore_completions.where(user_id: user.id).order(completed_at: :desc).first
  end

  # Visibility for a given calendar `date` and user. Fixed-pattern
  # schedules (daily/weekdays/weekly/monthly/yearly/custom) fire on their
  # pattern, less any day `done_shortly_before?` lets go. Relative schedules
  # anchor to `last_completed_day` for that user, falling back to starts_on /
  # created_at so the first appearance still happens.
  def matches_day?(date, user=nil, last_completed_day: :unset, anchor_last_day: :unset)
    return false unless scheduled?
    return false if excluded_dates.include?(date)

    if after_chore?
      return anchor_matches_day?(
        date,
        user,
        b_last_before_today: (last_completed_day == :unset ? nil : last_completed_day),
        anchor_last_day:     anchor_last_day,
      )
    end

    if relative?
      last = effective_last_completed_day(user, last_completed_day)
      if last
        interval, unit = relative_interval_unit
        due_on = advance(last, interval, unit)
        return date >= due_on
      else
        first = starts_on || created_at&.to_date
        return first.present? && date >= first
      end
    end

    return false if starts_on && date < starts_on

    on_pattern = (
      case freq
      when :daily    then true
      when :weekdays then (1..5).cover?(date.wday)
      when :weekly   then weekday_indices.include?(date.wday)
      when :monthly  then matches_month_day?(date)
      when :yearly   then starts_on && date.month == starts_on.month && date.day == starts_on.day
      when :custom   then matches_custom?(date)
      else false
      end
    )
    return false unless on_pattern

    !done_shortly_before?(date, user, last_completed_day)
  end

  # A pattern day is let go when the chore was done in the
  # `skip_if_done_within_days` days before it, so mail got on Monday makes
  # Tuesday's trip unnecessary. A completion ON the day is that day's own and
  # never skips it.
  #
  # `last_completed_day` is the caller's last completion before today. Checked
  # against an earlier day it can only be later than that day, which never
  # skips it - and a completion after a missed day has already cleared it.
  def done_shortly_before?(date, user, last_completed_day=:unset)
    days = skip_if_done_within_days.to_i
    return false unless days.positive?

    last = last_completed_day == :unset ? last_done_day_before(date, user) : last_completed_day
    last.present? && last < date && last >= date - days
  end

  # Anyone sharing the chore's cooldown counts, or anyone at all with no
  # viewer to scope by. Letting an occurrence go isn't doing it.
  def last_done_day_before(date, user=nil)
    scope = ChoreCompletion.where("chore_id = :id OR parent_chore_id = :id", id: id)
    scope = scope.where(user_id: cooldown_scope_user_ids(user)) if user
    scope.where(occurrence_skipped: false, day_key: ...date).maximum(:day_key)
  end

  # What every list, card, hearth and draw ranks the chore by: the highest of
  # its own priority, a bump still holding, and an escalation it has reached.
  # `outstanding_since` is the chore-day it has been waiting since, which only
  # ChoreSerializer knows; without it an escalation is never reached.
  def effective_priority(outstanding_since: nil, day: nil)
    levels = [priority]
    levels << priority_bump if bump_active?
    levels << escalate_to if escalated?(outstanding_since, day)
    levels.compact.max_by { |level| PRIORITY_LEVELS[level.to_sym] }.to_s
  end

  # For a caller holding a chore rather than a serializer. Only an escalation
  # needs a viewer's due date, so nothing else pays for working one out. With
  # no viewer it is read for whoever the chore is for.
  def effective_priority_for(user=nil, day: nil)
    return effective_priority unless escalation?

    viewer = user || assigned_to_user || created_by_user
    ChoreSerializer.new(self, viewer: viewer, day: day).effective_priority
  end

  def escalation?
    escalate_after_days.present? && escalate_to.present?
  end

  def escalated?(outstanding_since, day)
    return false unless escalation? && outstanding_since && day

    (day - outstanding_since).to_i >= escalate_after_days
  end

  # Whether the bump still holds: nothing has been done since it was set, by
  # anyone. Letting an occurrence go isn't doing it.
  def bump_active?
    return false if priority_bump.nil?
    return true if priority_bumped_at.nil?

    scope = ChoreCompletion.where("chore_id = :id OR parent_chore_id = :id", id: id)
    scope.where(occurrence_skipped: false, completed_at: priority_bumped_at..).none?
  end

  # Raises the chore until it's next done. "none"/"clear"/nil takes the bump
  # off. A level at or below its own priority is kept but changes nothing.
  def bump_priority!(level)
    return update!(priority_bump: nil, priority_bumped_at: nil) if Chore.clears_bump?(level)

    key = Chore.priority_key(level)
    raise ArgumentError, "unknown priority #{level.inspect}" if key.nil?

    update!(priority_bump: key, priority_bumped_at: Time.current)
  end

  # "none" is a priority level too, but nobody bumps a chore DOWN to none.
  # Said about a bump it means take the bump off.
  def self.clears_bump?(level)
    level.nil? || %w[none clear off].include?(level.to_s.strip.downcase)
  end

  # `matches_day?` narrowed to the day the chore ACTUALLY comes round, with
  # nothing that has merely been due since some earlier day.
  #
  # Both the relative and the after_chore branches of `matches_day?` answer
  # `date >= due_on`, so an overdue chore matches every day from then on,
  # forever. That is the right answer for "can this be done today" and the wrong
  # one for "is today the day" - and the two questions have been sharing a
  # method.
  #
  # ChoreSerializer#due_today? already tightened it for the Today tab, which is
  # why the app splits "due today" from overdue carryover correctly and the
  # briefing did not. The tightening lives here now so there is one answer.
  #
  # SPECIFICALLY DUE TODAY. Not overdue, not due next week - today only.
  def strictly_matches_day?(date, user=nil, last_completed_day: :unset, anchor_last_day: :unset)
    return false unless matches_day?(date, user, last_completed_day: last_completed_day, anchor_last_day: anchor_last_day)

    if relative?
      due_on = relative_due_on(user, last_completed_day: last_completed_day)
      return due_on.present? && due_on == date
    end

    if after_chore?
      a_last = anchor_last_day == :unset ? lookup_anchor_last_day(user) : anchor_last_day
      return false if a_last.nil?

      return after_chore_due_on_for(a_last) == date
    end

    true
  end

  def upcoming_days(from: Date.current, days: 7, user: nil)
    (from..(from + days)).select { |d| matches_day?(d, user) }
  end

  # The exact date a relative-scheduled chore becomes due for `user`,
  # anchored to their last completion (or starts_on/created_at when they
  # haven't done it yet). Returns nil for non-relative chores. Lets
  # callers distinguish "strictly due today" from "overdue since some
  # earlier day" — `matches_day?` conflates the two by returning true
  # for any date >= due_on.
  def relative_due_on(user=nil, last_completed_day: :unset)
    return nil unless relative?

    last = effective_last_completed_day(user, last_completed_day)
    if last
      interval, unit = relative_interval_unit
      advance(last, interval, unit)
    else
      starts_on || created_at&.to_date
    end
  end

  def excluded_dates
    Array(recurrence_data[:excluded_dates]).filter_map { |d| safe_date(d) }.to_set
  end

  # Date when an :after_chore follower becomes due, given a particular
  # anchor `last_day` (or nil for "never"). Used by the serializer's
  # `due_today?` to distinguish "newly due today" from "carryover from
  # a prior anchor completion."
  def after_chore_due_on_for(anchor_last_day)
    return nil if anchor_last_day.nil?

    interval, unit = after_chore_offset
    advance(anchor_last_day, interval, unit)
  end

  # Returns the anchor chore's most recent credited completion `day_key`
  # (or nil). Bulk callers should use
  # `ChoreSerializerContext#anchor_last_day_by_chore` instead — this is
  # the per-record fallback.
  #
  # The user scope comes from the ANCHOR, not from self: "when was the
  # mail last got?" is a question about the anchor chore, so a household
  # anchor has to count everyone's taps even when the follower reacting
  # to it is personal. Scoping by self meant a personal follower behind a
  # household anchor only ever saw its own user's completions and never
  # fired for anybody else. Family-aware for the same reason the bulk
  # path is — a parent-anchored follower fires when any sub-chore of the
  # parent is credited.
  #
  # EVERY completion counts, including anonymous ones. The question is
  # "did A get done", not "who earned it": laundry marked done by someone
  # outside the household still has to be folded. Filtering to `.credited`
  # here made anonymous mean done-for-cooldown (see `cooldown_elapsed?`)
  # and done-for-carryover but not-done-for-followers, which is the one
  # place the three disagreed.
  def lookup_anchor_last_day(user)
    return nil if anchor_chore_id.blank?
    return nil if user.nil?
    return nil if anchor_chore.nil?

    ChoreCompletion
      .where(user_id: anchor_chore.cooldown_scope_user_ids(user))
      .where("chore_id = :id OR parent_chore_id = :id", id: anchor_chore_id)
      .maximum(:day_key)
  end

  def cooldown_until_day_reset?
    threshold_seconds == THRESHOLD_DAY_RESET
  end

  # Has the cooldown for `user` elapsed (i.e. the next tap would pay)?
  # `last_completion` is accepted as an arg to avoid per-row queries
  # when iterating many chores — the today controller bulk-loads them.
  def cooldown_elapsed?(user, last_completion: :unset, now: Time.current)
    return true if threshold_seconds.to_i.zero?

    last = last_completion == :unset ? last_completion_for(user) : last_completion
    return true if last.blank?
    # Anonymous completions have payout_skipped=true but represent real
    # work — they hold the cooldown just like a paid completion.
    # Cooldown-skipped taps (payout_skipped without anonymous) don't
    # gate the next payout; treat as if no relevant completion exists.
    return true if last.payout_skipped && !last.anonymous

    if cooldown_until_day_reset?
      # Elapsed once we've crossed the ChoreDay boundary (4am).
      # Comparing day_keys is exact, so users see the cooldown end
      # at the same moment the Today view rolls over.
      return last.day_key != ChoreDay.current(user)
    end

    (last.completed_at + threshold_seconds.seconds) <= now
  end

  # The chore's "what would an attunement want?" payload. Mirrors
  # AgendaItem / ActionEvent / Spell — a single hash flattening the
  # common fields plus an `action` discriminator the attunement can
  # filter on (`chore action:archived`, `chore action:created`).
  def arcana_attrs(action:)
    {
      id:                       id,
      action:                   action,
      name:                     name,
      short_name:               display_short_name,
      icon:                     icon,
      reward_pebbles:           reward_pebbles,
      priority:                 priority,
      effective_priority:       effective_priority,
      priority_bump:            (priority_bump if bump_active?),
      escalate_after_days:      escalate_after_days,
      escalate_to:              escalate_to,
      skip_if_done_within_days: skip_if_done_within_days,
      target_count:             target_count,
      threshold_seconds:        threshold_seconds,
      sharing_mode:             sharing_mode,
      one_off:                  one_off,
      archived:                 archived?,
      marked_due_at:            marked_due_at&.iso8601(3),
      created_by_user_id:       created_by_user_id,
      assigned_to_user_id:      assigned_to_user_id,
      parent_chore_id:          parent_chore_id,
    }
  end

  private

  def default_chore_household_from_creator
    return if chore_household_id.present?
    return if created_by_user.nil?

    # Fall back to a direct membership lookup when the cached
    # users.chore_household_id is stale (e.g. mid-test after a
    # membership row was created on this same user object).
    self.chore_household_id = created_by_user.chore_household_id ||
      ChoreHouseholdMembership.where(user_id: created_by_user_id).pick(:chore_household_id)
  end

  def invoke_created
    ::Arcana.invoke(created_by_user, :chore, with_arcana_attrs(arcana_attrs(action: :created)))
  end

  def invoke_updated
    # Surface the most-specific lifecycle event so attunements can match
    # the exact thing they care about (archive, mark-due, etc.) without
    # filtering every `:updated` event for the column they want.
    # Completion-driven clears use update_columns and skip callbacks,
    # so an `:unmarked_due` event here only fires for explicit user
    # clears (UI button or Arcana Chore.unmark_due) — not for a clear that
    # happened because the chore was completed.
    action = (
      if saved_change_to_archived_at? && archived_at.present?
        :archived
      elsif saved_change_to_marked_due_at?
        marked_due_at.present? ? :marked_due : :unmarked_due
      else
        :updated
      end
    )
    ::Arcana.invoke(created_by_user, :chore, with_arcana_attrs(arcana_attrs(action: action)))
  end

  def invoke_destroyed
    ::Arcana.invoke(created_by_user, :chore, with_arcana_attrs(arcana_attrs(action: :destroyed)))
  end

  def broadcast_chore_change
    ChoreBroadcaster.broadcast_changes!(created_by_user, self)
  end

  def sync_chore_list
    ChoreListSync.enqueue_for_household(chore_household_id)
  end

  def sync_agenda
    ChoreAgenda.enqueue(chore_household_id)
  end

  # Sub-chore rules:
  #   * must be a one-off (sub-chores are always single-shot)
  #   * parent cannot itself be a sub-chore (single-level only — chains
  #     would make the credit redirect ambiguous)
  #   * parent must live in the same household (cross-household credit
  #     would silently move pebbles between households)
  #   * cannot point at self
  def sub_chore_constraints
    return if parent_chore_id.blank?

    if parent_chore_id == id
      errors.add(:parent_chore_id, "cannot point at the chore itself")
      return
    end

    parent = parent_chore || Chore.find_by(id: parent_chore_id)
    if parent.nil?
      errors.add(:parent_chore_id, "does not exist")
      return
    end
    errors.add(:parent_chore_id, "cannot itself be a sub-chore") if parent.parent_chore_id.present?
    errors.add(:parent_chore_id, "cannot be a one-off") if parent.one_off
    errors.add(:parent_chore_id, "must be in the same household") if parent.chore_household_id != chore_household_id
  end

  def cascade_archive_to_sub_chores
    return unless archived?
    return if parent_chore_id.present? # sub-chores don't have sub-chores
    return if dispel_write # the walk puts each sub-chore back itself

    live = Chore.where(parent_chore_id: id, archived_at: nil)
    ::Dispellable.capture_update_all(live, archived_at: Time.current, updated_at: Time.current)
  end

  def threshold_seconds_is_valid_sentinel_or_positive
    return if threshold_seconds.nil? || threshold_seconds == THRESHOLD_DAY_RESET
    return if threshold_seconds.positive?

    errors.add(:threshold_seconds, "must be positive or the day-reset sentinel (-1)")
  end

  # Validates an `:after_chore` chore's anchor: must be set, must point
  # at a different chore in the same household, and walking the anchor
  # chain must not cycle back to self.
  def anchor_chore_is_valid
    return unless after_chore?

    aid = anchor_chore_id
    if aid.blank?
      errors.add(:recurrence, "after_chore requires an anchor_chore_id")
      return
    end
    if aid == id
      errors.add(:recurrence, "anchor_chore_id cannot point at the chore itself")
      return
    end

    anchor = Chore.find_by(id: aid)
    if anchor.nil?
      errors.add(:recurrence, "anchor_chore_id does not exist")
      return
    end
    if anchor.chore_household_id != chore_household_id
      errors.add(:recurrence, "anchor_chore must belong to the same household")
      return
    end

    cursor = anchor
    seen = Set.new([id].compact)
    ANCHOR_CHAIN_MAX_DEPTH.times do
      break if cursor.nil?

      if seen.include?(cursor.id)
        errors.add(:recurrence, "anchor_chore_id forms a cycle")
        return
      end

      seen << cursor.id
      next_id = cursor.anchor_chore_id
      break if next_id.blank?

      cursor = Chore.find_by(id: next_id)
    end
  end

  def effective_last_completed_day(user, last_completed_day)
    return last_completed_day unless last_completed_day == :unset
    return nil if user.nil?

    chore_completions.where(user_id: user.id).maximum(:day_key)
  end

  def relative_interval_unit
    interval = [recurrence_data[:interval].to_i, 1].max
    unit = (recurrence_data[:unit].to_s.presence || :day).to_sym
    unit = :day unless RELATIVE_UNITS.include?(unit)
    [interval, unit]
  end

  # Like `relative_interval_unit`, but allows interval=0 so a chore
  # can surface the moment its anchor is completed (no waiting).
  def after_chore_offset
    interval = [recurrence_data[:interval].to_i, 0].max
    unit = (recurrence_data[:unit].to_s.presence || :day).to_sym
    unit = :day unless AFTER_CHORE_UNITS.include?(unit)
    [interval, unit]
  end

  # The :after_chore predicate. `b_last_before_today` is B's last
  # completed day strictly before `date` (passed in from the serializer
  # so B's own mid-day completion can't drop B from today's Scheduled).
  # `anchor_last_day` is the anchor chore's most-recent credited
  # `day_key` under B's cooldown user scope; the serializer context
  # bulk-loads it. When omitted (:unset) we fall back to a lazy query.
  def anchor_matches_day?(date, user, b_last_before_today:, anchor_last_day: :unset)
    return false if anchor_chore_id.blank?

    a_last_day = anchor_last_day == :unset ? lookup_anchor_last_day(user) : anchor_last_day
    return false if a_last_day.nil?

    interval, unit = after_chore_offset
    due_on = advance(a_last_day, interval, unit)
    return false if date < due_on

    return true if b_last_before_today.nil?

    a_last_day > b_last_before_today
  end

  def advance(date, interval, unit)
    case unit
    when :day   then date + interval
    when :week  then date + (interval * 7)
    when :month then date >> interval
    end
  end

  def safe_date(value)
    Date.parse(value.to_s)
  rescue ArgumentError, TypeError
    nil
  end

  def weekday_indices
    Array(recurrence_data[:by_day]).filter_map { |d|
      WEEKDAY_KEYS.index(d.to_s.downcase.to_sym)
    }
  end

  def month_days
    Array(recurrence_data[:by_month_day]).map(&:to_i)
  end

  def matches_month_day?(date)
    # Nth-weekday-of-month: "second Tuesday" → by_set_pos: 2 + by_day: ["tue"],
    # "last Friday" → by_set_pos: -1 + by_day: ["fri"].
    if recurrence_data[:by_set_pos].present? && recurrence_data[:by_day].present?
      matches_nth_weekday_of_month?(date)
    else
      month_days.include?(date.day) ||
        (month_days.include?(-1) && date.day == date.end_of_month.day)
    end
  end

  def matches_nth_weekday_of_month?(date)
    set_pos = recurrence_data[:by_set_pos].to_i
    target_key = Array(recurrence_data[:by_day]).first
    target_wday = WEEKDAY_KEYS.index(target_key.to_s.downcase.to_sym)
    return false if target_wday.nil? || date.wday != target_wday

    if set_pos == -1
      (date + 7).month != date.month
    else
      ((date.day - 1) / 7) + 1 == set_pos
    end
  end

  def matches_custom?(date)
    return false if starts_on.blank?

    interval = [recurrence_data[:interval].to_i, 1].max
    unit = (recurrence_data[:unit].to_s.presence || :day).to_sym
    unit = :day unless CUSTOM_UNITS.include?(unit)

    case unit
    when :day   then ((date - starts_on).to_i % interval).zero?
    when :week  then (((date - starts_on).to_i / 7) % interval).zero? && date.wday == starts_on.wday
    when :month then ((((date.year * 12) + date.month) - ((starts_on.year * 12) + starts_on.month)) % interval).zero? && date.day == starts_on.day
    end
  end
end
