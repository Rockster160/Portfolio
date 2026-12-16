# == Schema Information
#
# Table name: lore
#
#  id                :bigint           not null, primary key
#  category          :integer
#  check_in_at       :datetime
#  checked_in_at     :datetime
#  content           :text             not null
#  expires_at        :datetime
#  kind              :integer          default("concept"), not null
#  last_touched_at   :datetime
#  last_used_at      :datetime
#  metadata          :jsonb            not null
#  priority          :integer          default(0), not null
#  relevant_at       :datetime
#  severity          :integer          default(0), not null
#  status            :integer          default("active"), not null
#  summary           :text
#  surfaced_at       :datetime
#  tags              :jsonb            not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  source_message_id :bigint
#  user_id           :bigint           not null

#
# Everything Familiar holds about a person, in one table.
#
# This was two: `lore` (durable facts) and `familiar_ideas` (thoughts
# handed over to hold). They were the same record wearing different names — both
# are something kept about a person, retrieved later, and eventually resolved or
# forgotten — and keeping them apart meant two search paths, two recall rules,
# and no way for "we forgot the sleeping bags" to be both a fact worth keeping
# and a thing to bring up next time camping comes round.
#
# `kind` is what sort of record it is, `tags` is how it gets found, `category`
# is which pile a stashed thought was filed into. Three fields, three jobs.
class Lore < ApplicationRecord
  include Dispellable

  # Stamped every time a piece of lore is read into a prompt.
  dispellable label: ->(lore) { lore.summary.presence || lore.content.to_s.truncate(40) },
    ignore: [:last_used_at, :surfaced_at, :last_touched_at]

  belongs_to :user
  belongs_to :source_message, class_name: "Message", optional: true

  # Same query syntax as emails and bank transactions — `kind:followup
  # who:<name> severity>50 tag:health -status:dropped`, with AND/OR/NOT. A bare
  # word searches the prose.
  #
  # `kind`, `status` and `category` are integer enum columns, so each needs a
  # scope rather than the default ILIKE — matching "followup" against a `3`
  # finds nothing and says so silently.
  search_terms :id, :content, :summary,
    kind:      :search_kind,
    status:    :search_status,
    category:  :search_category,
    who:       :search_who,
    tag:       :search_tag,
    note:      :search_note,
    severity:  :severity,
    priority:  :priority,
    timestamp: :created_at

  # The thread. Optional by design — a `concept` never grows one, a `followup`
  # collects one every time the person gives an update.
  has_many :notes, -> { ordered },
    class_name: "LoreNote", inverse_of: :lore, dependent: :destroy

  # concept    → a durable fact about them or their world ("log means chore").
  # preference → how they want things done. The ONLY kind that ships inline in
  #              every prompt; see Familiar::Personality#lore_block.
  # stash      → a thought they handed over to hold. Has a pile and a category.
  # followup   → something worth coming back to ask about. Carries check_in_at.
  enum :kind, { concept: 0, preference: 1, stash: 2, followup: 3 }, prefix: :kind

  # active   → live.
  # deferred → pushed out (see remind_after's successor, relevant_at).
  # done     → resolved.
  # dropped  → told to forget it.
  enum :status, { active: 0, deferred: 1, done: 2, dropped: 3 }, prefix: :status

  # Carried over from familiar_ideas. nil until a dumped thought has been sorted.
  enum :category, { me: 0, home: 1, work: 2 }, prefix: :cat

  MAX_CONTENT = 500
  MAX_SUMMARY = 200

  # How important this is, on a scale rather than in buckets. 0 means keep it
  # but never raise it; 100 means it is the biggest thing in their life and will
  # be for a while. The middle is where nearly everything lives, which is
  # exactly why a four-value enum couldn't carry it.
  SEVERITY_RANGE = (0..100)

  # Below this, a record is never a candidate for an unprompted check-in. It can
  # still be recalled, searched and used — it just isn't worth interrupting for.
  CHECK_IN_FLOOR = 25

  # The floor for a follow-up about something dated - an interview, an
  # application, a plan with a friend - to be asked about once the date has
  # been. Lower, because "how did it go?" is the question the date was kept
  # for, and asked once; a reminder kept only for its moment sits under it and
  # is never asked about.
  AFTER_DATE_FLOOR = 18

  # How long after its date a follow-up stays in view in conversation, for
  # Familiar to bring up if a moment for it comes.
  CAME_ROUND_FOR = 2.days

  # The mirror of the floor, and it exists for the same reason: the floor says
  # a small thing is never worth interrupting for, and this says a big one is
  # never left for months before anybody asks.
  #
  # A heavy piece of lore written as "out of a job before the end of the year" read as
  # a DATE schedules its check-in months away; read as a person, the answer is
  # tomorrow. The prompt says so, and this is what holds when it doesn't.
  #
  # It bounds the FREEHAND distance only. `relevant_at` still wins the max in
  # `Familiar::Compile::Toolbox#arm`, so a genuinely dated thing — surgery in three
  # weeks — keeps its slot on the far side of the surgery. Which is also why
  # the prompt insists a future date belongs in `relevant_days`: that is the
  # field this deliberately cannot reach.
  CHECK_IN_HORIZON = {
    71..100 => 2,    # the big ones: job loss, illness, bereavement
    51..70  => 7,
    25..50  => 30,
  }.freeze

  validates :content, presence: true, length: { maximum: MAX_CONTENT }
  validates :summary, length: { maximum: MAX_SUMMARY }, allow_nil: true
  validates :severity, inclusion: { in: SEVERITY_RANGE }

  scope :recent, -> { order(created_at: :desc) }

  # Not expired. Durable records have a null expires_at and are always active.
  scope :unexpired, ->(now=Time.current) { where("expires_at IS NULL OR expires_at > ?", now) }

  # Kept for the handful of callers that predate the merge.
  scope :active, ->(now=Time.current) { unexpired(now) }

  scope :live, -> { where(status: [:active, :deferred]) }

  # Live AND actually due to be seen. A deferred thought and a follow-up waiting
  # on next week's surgery are the same state, so one field answers both:
  # `relevant_at` in the future means hold it back without closing it.
  scope :surfaceable, ->(now=Time.current) {
    live.where("relevant_at IS NULL OR relevant_at <= ?", now)
  }

  # The set that ships inline in EVERY prompt. Deliberately only preferences:
  # how someone wants things done is useless if it has to be looked up, because
  # the moment it applies is the moment nobody thought to look.
  #
  # Everything else is reached by tag through search_lore. That replaced a
  # flat `limit(30)` on all lore ordered by reinforcement count, which
  # silently dropped the tail — and dropped it worst for a fact mentioned once
  # and never repeated, which is precisely the kind most worth having kept.
  #
  # `surfaceable` is doing two jobs here, and it was missing from both. It holds
  # back a piece of lore whose `relevant_at` has not arrived - the `carried` scope below
  # has always had that gate and says why - without it a preference dated days
  # ahead gets read out in a briefing early, with its own relative wording
  # ("about 6 days away") taken as today's
  # arithmetic. It also drops a `dropped` one, which matters because dispelling a
  # `remember` sets exactly that status (Familiar::Reverter) - so until now, taking
  # a piece of lore back left it riding in every prompt.
  scope :always_loaded, -> { surfaceable.unexpired.kind_preference.order(Arel.sql("priority DESC, created_at DESC")) }

  # How heavy something has to be before it rides in EVERY prompt instead of
  # waiting to be searched for.
  #
  # `always_loaded` carries preferences for a reason that reads as narrow and
  # isn't: the moment a thing applies is the moment nobody thinks to look it
  # up. That is just as true of what is going on in someone's life. A person
  # who says they feel awful is usually talking about the thing already on
  # file, and a companion that has to decide to go and look will not - nothing
  # in "feeling stressed today" says search. It asks what is wrong instead,
  # which is the one answer that proves it wasn't holding anything.
  #
  # The floor is what keeps this from becoming the flat `limit(30)` the recall
  # cap used to be. Severity is already the axis for "how much this matters to
  # them", and above the halfway mark is a short list by construction - the
  # things a friend would still have in mind, not every fact ever written down.
  CARRY_FLOOR = 50

  # And a ceiling, because a prompt-resident block has to stay bounded. Ordered
  # by severity, so what falls off the end is the lightest of the heavy ones -
  # the opposite of the old cap, which dropped by how OFTEN a thing had come up
  # and so shed the mentioned-once fact first.
  CARRY_LIMIT = 6

  # What they are carrying right now. Excludes `preference` (already inline via
  # `always_loaded`, and duplicating it would have the pet reading its own
  # instructions twice) and `stash` (open loops, which have their own block and
  # their own question). `surfaceable` is what holds back a dated one - next
  # month's surgery is severe today and is not what is going on today.
  scope :carried, ->(now=Time.current) {
    surfaceable(now).unexpired(now).where(
      kind: [:concept, :followup],
    ).where(
      severity: CARRY_FLOOR..,
    ).order(
      Arel.sql("severity DESC, created_at DESC"),
    ).limit(CARRY_LIMIT)
  }

  # Ordered for recall: severity first (what matters most), then reinforcement,
  # then recency.
  scope :for_recall, -> { unexpired.order(Arel.sql("severity DESC, priority DESC, created_at DESC")) }

  # --- search terms -------------------------------------------------------
  # Each takes however many values the query gave it and ORs them, so
  # `(kind:stash OR kind:concept)` reads as one clause.
  def self.search_words(values)
    Array.wrap(values).flatten.compact_blank.map { |value| value.to_s.downcase.strip }
  end

  scope :search_kind, ->(*qs) {
    found = search_words(qs).filter_map { |word| kinds[word] }
    found.any? ? where(kind: found) : none
  }

  scope :search_status, ->(*qs) {
    found = search_words(qs).filter_map { |word| statuses[word] }
    found.any? ? where(status: found) : none
  }

  scope :search_category, ->(*qs) {
    words = search_words(qs)
    found = words.filter_map { |word| categories[word] }
    # `category:none` is the one worth asking for by name — a stash row with no
    # pile is exactly what you go looking for, and an IN on NULL matches nothing.
    next where(category: nil) if words.intersect?(%w[none nil null unsorted])

    found.any? ? where(category: found) : none
  }

  # `first_name` is a method with a hardcoded map behind it, not a column, so
  # the match runs in Ruby across the handful of people who have lore at
  # all rather than as SQL against a column that doesn't exist.
  scope :search_who, ->(*qs) {
    terms = search_words(qs)
    next none if terms.empty?

    people = ::User.where(id: Lore.distinct.select(:user_id))
    ids = people.select { |user|
      haystack = "#{user.first_name} #{user.username}".downcase
      terms.any? { |term| haystack.include?(term) }
    }.map(&:id)

    ids.any? ? where(user_id: ids) : none
  }

  scope :search_tag, ->(*qs) {
    terms = search_words(qs)
    next none if terms.empty?

    where(terms.map { "lore.tags @> ?" }.join(" OR "), *terms.map { |term| [term].to_json })
  }

  scope :search_note, ->(*qs) {
    terms = search_words(qs).map { |word| "%#{word}%" }
    next none if terms.empty?

    notes = LoreNote.where(terms.map { "body ILIKE ?" }.join(" OR "), *terms)
    where(id: notes.select(:lore_id))
  }

  # The SQL half of `check_in_plannable?`, and it has to agree with it: both
  # were `kind: followup` and both now read severity instead, so that a fact
  # held inline can also be one somebody gets asked about. See the note on
  # `check_in_plannable?` for why that had to stop being a kind.
  scope :check_in_armed, -> {
    dated = kind_followup.where.not(relevant_at: nil).where(severity: AFTER_DATE_FLOOR..)
    live.unexpired.and(where(severity: CHECK_IN_FLOOR..).or(dated))
  }

  # Follow-ups whose date came round in the last CAME_ROUND_FOR and that
  # nobody has asked about since: what Familiar may bring up in conversation.
  scope :came_round, ->(now=Time.current) {
    live.unexpired(now).kind_followup.where(
      relevant_at: (now - CAME_ROUND_FOR)..now,
      severity:    AFTER_DATE_FLOOR..,
    ).where(
      "checked_in_at IS NULL OR checked_in_at < relevant_at",
    ).order(relevant_at: :desc)
  }

  # Records with a check-in armed and due. `relevant_at` gates whether it is
  # live yet at all — a parent's surgery next week is severe now and worth
  # nothing until the week turns.
  scope :check_in_due, ->(now=Time.current) {
    check_in_armed.where.not(check_in_at: nil)
      .where(check_in_at: ..now)
      .where("relevant_at IS NULL OR relevant_at <= ?", now)
  }

  # Everything with a check-in still ahead of it, for the re-planner.
  scope :check_in_pending, ->(now=Time.current) {
    check_in_armed.where("check_in_at > ?", now)
  }

  PRIORITY_CAP = 100

  # Re-mention of something we already hold: stamp it fresh and nudge priority
  # rather than storing a duplicate. Reinforced records stay near the top; ones
  # that go cold sink so they can be curated later.
  def reinforce!
    update_columns(
      last_used_at: Time.current,
      priority:     [priority + 1, PRIORITY_CAP].min,
      updated_at:   Time.current,
    )
  end

  CATEGORY_LABELS = { "me" => "Me", "home" => "Home", "work" => "Work" }.freeze

  def category_label
    CATEGORY_LABELS[category] || "Unsorted"
  end

  # `followup` is the only one `humanize` gets wrong.
  KIND_LABELS = {
    "concept"    => "Concept",
    "preference" => "Preference",
    "stash"      => "Stash",
    "followup"   => "Follow-up",
  }.freeze

  def self.kind_label(kind) = KIND_LABELS[kind.to_s] || kind.to_s.humanize

  def kind_label = self.class.kind_label(kind)

  # Tags as a plain array of strings, however the column got written. jsonb will
  # happily hold a hash or a string, and a nil-safe reader here is cheaper than
  # every caller guarding.
  def tag_list
    case tags
    when Array then tags.map { |t| t.to_s.downcase.strip }.reject(&:empty?)
    when String then tags.split(",").map { |t| t.strip.downcase }.reject(&:empty?)
    else []
    end
  end

  def tag_list=(values)
    self.tags = Array(values).map { |t| t.to_s.downcase.strip }.reject(&:empty?).uniq
  end

  # Does this record answer to `term`? Tags first, then the category, so a
  # single search path covers both without the caller knowing which one holds
  # the word.
  def tagged?(term)
    needle = term.to_s.downcase.strip
    return false if needle.empty?

    tag_list.include?(needle) || category.to_s == needle
  end

  # The longest this may wait before it is asked about, in days, or nil when
  # nothing is heavy enough to bound.
  def check_in_horizon_days
    CHECK_IN_HORIZON.find { |band, _days| band.cover?(severity.to_i) }&.last
  end

  # Worth PLANNING a check-in for: live, and heavy enough to interrupt for.
  # Deliberately says nothing about `relevant_at` — next week's surgery very
  # much needs a slot, it just needs one on the far side of the surgery.
  #
  # KIND IS NOT PART OF IT. This required `kind_followup?`, which made "hold
  # this AND come back to me about it" impossible to express: `preference` is
  # the kind that ships inline in every prompt (`always_loaded`), `followup` is
  # the kind that could be asked about, and a fact could be one or the other.
  # Being told somebody has lost their job is both, and it is the ordinary
  # case rather than an exotic one.
  #
  # Worse, it failed SILENTLY in the direction that looks like it worked.
  # Compile::Toolbox#arm sets `check_in_at` on whatever it is handed and only
  # promotes `concept` to `followup` — so a preference armed with
  # `check_in_days` got a real timestamp, showed up nowhere in `replan!`, and
  # was never asked. A row that says it will come back to you and doesn't.
  #
  # Severity is the gate that was always doing the work: it defaults to 0 and
  # the floor is 25, so nothing acquires a check-in by losing this clause -
  # something has to have been given weight on purpose.
  #
  # An expired row is a fact that has stopped being true, so asking about it
  # reads it out as if it still were.
  def check_in_plannable?
    (status_active? || status_deferred?) && worth_asking? && (expires_at.nil? || expires_at.future?)
  end

  # Heavy enough to interrupt for, or a dated follow-up worth asking how it
  # went. The Ruby half of `check_in_armed`.
  def worth_asking?
    return true if severity >= CHECK_IN_FLOOR

    kind_followup? && relevant_at.present? && severity >= AFTER_DATE_FLOOR
  end

  # Worth ASKING about right now. Everything above, plus a `relevant_at` that
  # has actually arrived. Splitting the two is what stops a re-plan either
  # forgetting a dated follow-up or firing it early.
  def check_in_candidate?(now=Time.current)
    check_in_plannable? && (relevant_at.blank? || relevant_at <= now)
  end

  # ---- thread helpers, carried over from FamiliarIdea ----

  # How long this has been sitting, at the resolution that matters for something
  # measured in days rather than minutes.
  #
  # BOTH ends are read in the person's timezone. There is no `config.time_zone`,
  # so `Date.current` and `created_at.to_date` are both UTC dates, and in MDT
  # every evening past 6pm has already rolled over - which is the whole band
  # `Familiar::CheckIns::BANDS` calls "the common one" for a check-in, plus all of
  # `night`. A piece of lore seeded 28 hours after it was written gets announced as
  # "2 days". Callers may pass a Time or a
  # Date; a Date is taken as already-local and used as-is.
  def waiting_label(now=Time.current)
    zone  = ::ActiveSupport::TimeZone[user&.timezone.to_s] || ::Time.zone
    today = now.is_a?(::Date) && !now.is_a?(::DateTime) ? now : now.in_time_zone(zone).to_date
    days  = (today - created_at.in_time_zone(zone).to_date).to_i
    case days
    when ..0   then "today"
    when 1     then "since yesterday"
    when 2..13 then "#{days} days"
    else            "#{days / 7} weeks"
    end
  end

  # A thread is one somebody came back to. One-note-and-done is the common case
  # and reads as an ordinary held item; the ones worth treating differently are
  # the ones that grew.
  def thread?
    notes.loaded? ? notes.any? : notes.exists?
  end

  def touched_at
    last_touched_at || created_at
  end

  # "3 notes, last week" — how much is in here and how warm it still is. Nil for
  # a record nobody has added to.
  def thread_label(now=Time.current)
    count = notes.loaded? ? notes.size : notes.count
    return nil if count.zero?

    ["#{count} #{"note".pluralize(count)}", "last #{touched_ago(now)}"].join(", ")
  end

  # The seed plus everything added to it, oldest first, as one readable block.
  def transcript(now=Time.current)
    lines = ["[seed, #{waiting_label(now)}] #{content.to_s.strip}"]
    notes.each { |n| lines << "[#{"you, " if n.from_companion?}#{n.age_label(now)}] #{n.body.to_s.strip}" }
    lines.join("\n")
  end

  # What a search result or an admin row calls this.
  def label
    summary.presence || content.to_s.truncate(120)
  end

  private

  def touched_ago(now)
    days = (now.to_date - touched_at.to_date).to_i
    case days
    when ..0   then "today"
    when 1     then "yesterday"
    when 2..6  then "#{days}d ago"
    when 7..13 then "week"
    else            "#{days / 7}w ago"
    end
  end
end
