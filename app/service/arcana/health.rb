# What is wrong with a person's automations right now, in four buckets:
#
#   failing - runs that errored inside FAILING_WINDOW
#   silent  - enabled spells that stopped running relative to their own cadence
#   noisy   - spells running far above their own trailing daily rate
#   orphans - invocation scopes seen on the bus that no enabled spell is attuned to
#
# Every cast_logs query is bounded by LOOKBACK and grouped by spell, so the cost
# is one aggregate over a month of rows for the spells in view, plus one
# DISTINCT ON for the latest failure of each failing spell.
class Arcana::Health
  LOOKBACK = 30.days
  FAILING_WINDOW = 7.days
  ORPHAN_WINDOW = 7.days
  NOISY_WINDOW = 24.hours
  # Trailing days the noisy rate is compared against, ending where the 24h
  # window starts.
  BASELINE_DAYS = 14
  # Below this many runs in a day nothing is noisy, however quiet it usually is.
  NOISY_MIN_RUNS = 20
  NOISY_FACTOR = 3
  # An attuned spell needs this many runs in LOOKBACK before its gaps say
  # anything about how often it should fire.
  CADENCE_MIN_RUNS = 3
  SILENT_FACTOR = 3
  SILENT_MIN_GAP = 1.day
  # A spell that has never run is only silent once it has had time to.
  NEVER_RUN_GRACE = 7.days
  # The columns of one `stats` row, in the order the aggregate plucks them.
  STAT_KEYS = %i[
    run_count
    first_run_at
    last_run_at
    recent_count
    baseline_count
    failed_count
    last_failed_at
    last_success_at
  ].freeze
  # An anchor (`sun:sunset-5m`) has no fixed period; it resolves once a day.
  ANCHOR_INTERVAL = 1.day

  Failing = Struct.new(:spell, :failed_count, :last_failed_at, :cast_log_id, :error, :recovered, keyword_init: true) {
    def at = last_failed_at
  }
  # `reason` is :prophecy (behind its schedule), :unschedulable (has a prophecy that
  # resolves to no next time), :cadence (quiet well past its usual gap) or
  # :never (has an attunement and has never run).
  Silent = Struct.new(:spell, :reason, :last_run_at, :expected_every, :at, keyword_init: true)
  Noisy = Struct.new(:spell, :recent_count, :daily_average, :last_run_at, keyword_init: true) {
    def at = last_run_at
  }
  Orphan = Struct.new(:scope, :user, :last_seen_at, keyword_init: true) {
    def at = last_seen_at
  }

  attr_reader :user, :view_scope, :now

  def self.call(...) = new(...)

  def initialize(user, view_scope: :mine, now: Time.current)
    @user = user
    @view_scope = view_scope.to_sym == :all ? :all : :mine
    @now = now
  end

  def spells
    @spells ||= (
      scope = Spell.active.enabled.includes(:user)
      scope = scope.where(id: user.accessible_spells.pluck(:id)) if view_scope == :mine
      scope.to_a
    )
  end

  def failing
    @failing ||= (
      rows = stats.select { |_id, row| row[:failed_count].positive? }
      latest = latest_failures(rows.keys)
      rows.map { |spell_id, row|
        cast_log = latest[spell_id]
        Failing.new(
          spell:          spell_lookup[spell_id],
          failed_count:   row[:failed_count],
          last_failed_at: row[:last_failed_at],
          cast_log_id:    cast_log&.id,
          error:          cast_log&.error,
          recovered:      row[:last_success_at].present? && row[:last_success_at] > row[:last_failed_at],
        )
      }.sort_by { |item| -item.at.to_f }
    )
  end

  def silent
    @silent ||= spells.filter_map { |spell| silent_entry(spell) }.sort_by { |item| -item.at.to_f }
  end

  def noisy
    @noisy ||= spells.filter_map { |spell|
      row = stats[spell.id]
      next if row.nil? || row[:recent_count] < NOISY_MIN_RUNS

      average = row[:baseline_count].to_f / BASELINE_DAYS
      next if row[:recent_count] < NOISY_FACTOR * [average, 1].max

      Noisy.new(
        spell:         spell,
        recent_count:  row[:recent_count],
        daily_average: average.round(1),
        last_run_at:   row[:last_run_at],
      )
    }.sort_by { |item| -item.at.to_f }
  end

  def orphans
    @orphans ||= (
      shapes = InvocationShape.where(last_seen_at: (now - ORPHAN_WINDOW)..).includes(:user)
      shapes = shapes.where(user_id: user.id) if view_scope == :mine
      shapes.to_a.reject { |shape| heard?(shape.user_id, shape.scope) }.map { |shape|
        Orphan.new(scope: shape.scope, user: shape.user, last_seen_at: shape.last_seen_at)
      }.sort_by { |item| -item.at.to_f }
    )
  end

  def problem_count
    failing.size + silent.size + noisy.size + orphans.size
  end

  # Seconds between expected runs for a prophecy string, the shortest of its
  # `|`-separated pieces. nil when no piece is readable.
  def self.prophecy_interval(prophecy)
    prophecy.to_s.split(/\s*\|\s*/).filter_map { |piece|
      next ANCHOR_INTERVAL.to_i if ::AnchorExpression.parse(piece)

      ::Fugit::Cron.parse(piece)&.rough_frequency
    }.min
  end

  private

  def spell_lookup
    @spell_lookup ||= spells.index_by(&:id)
  end

  def silent_entry(spell)
    return prophecy_silent(spell) if spell.prophecy.present?
    return if spell.attunement.blank? || spell.sigil?

    attunement_silent(spell)
  end

  def prophecy_silent(spell)
    interval = self.class.prophecy_interval(spell.prophecy)
    last_run = spell.last_cast_at
    if interval.nil? || spell.next_cast_at.nil?
      return Silent.new(spell: spell, reason: :unschedulable, last_run_at: last_run, at: last_run || spell.created_at)
    end

    allowed = [interval * 2, interval + 30.minutes.to_i].max
    since = last_run || spell.created_at
    return if since + allowed > now

    Silent.new(
      spell: spell, reason: :prophecy, last_run_at: last_run, expected_every: interval, at: since + allowed,
    )
  end

  def attunement_silent(spell)
    last_run = spell.last_cast_at
    if last_run.nil?
      return if spell.created_at + NEVER_RUN_GRACE > now

      return Silent.new(spell: spell, reason: :never, at: spell.created_at + NEVER_RUN_GRACE)
    end

    row = stats[spell.id]
    return if row.nil? || row[:run_count] < CADENCE_MIN_RUNS

    gap = (row[:last_run_at] - row[:first_run_at]) / (row[:run_count] - 1)
    allowed = [gap * SILENT_FACTOR, SILENT_MIN_GAP.to_i].max
    return if last_run + allowed > now

    Silent.new(
      spell: spell, reason: :cadence, last_run_at: last_run, expected_every: gap.round, at: last_run + allowed,
    )
  end

  # One grouped pass over LOOKBACK for every spell in view.
  def stats
    return @stats if defined?(@stats)
    return @stats = {} if spells.empty?

    @stats = (
      failed = CastLog.statuses[:failed]
      success = CastLog.statuses[:success]
      recent_from = now - NOISY_WINDOW
      baseline_from = recent_from - BASELINE_DAYS.days
      failing_from = now - FAILING_WINDOW
      rows = CastLog.where(spell_id: spells.map(&:id), started_at: (now - LOOKBACK)..now).group(:spell_id).pluck(
        :spell_id,
        Arel.sql("COUNT(*)"),
        Arel.sql("MIN(started_at)"),
        Arel.sql("MAX(started_at)"),
        sql("COUNT(*) FILTER (WHERE started_at >= ?)", recent_from),
        sql("COUNT(*) FILTER (WHERE started_at >= ? AND started_at < ?)", baseline_from, recent_from),
        sql("COUNT(*) FILTER (WHERE status = ? AND started_at >= ?)", failed, failing_from),
        sql("MAX(started_at) FILTER (WHERE status = ? AND started_at >= ?)", failed, failing_from),
        sql("MAX(started_at) FILTER (WHERE status = ?)", success),
      )
      rows.to_h { |spell_id, *values| [spell_id, STAT_KEYS.zip(values).to_h] }
    )
  end

  def latest_failures(spell_ids)
    return {} if spell_ids.empty?

    scope = CastLog.failed.where(spell_id: spell_ids, started_at: (now - FAILING_WINDOW)..now)
    scope = scope.select("DISTINCT ON (spell_id) cast_logs.*").order(:spell_id, started_at: :desc)
    scope.includes(:payload).index_by(&:spell_id)
  end

  def sql(fragment, *binds)
    Arel.sql(ActiveRecord::Base.sanitize_sql_array([fragment, *binds]))
  end

  # Mirrors Spell.by_attunement: an invocation reaches a spell when any token of the
  # attunement starts with the scope. An invocation is matched against the spells
  # accessible to the person it fired for, and lookouts ride the same bus.
  def heard?(user_id, scope)
    pattern = /(^|\s)#{Regexp.escape(scope)}(~|:|$)/i
    attunements_by_user[user_id].to_a.any? { |attunement| attunement.match?(pattern) } ||
      lookout_scopes_by_user[user_id].to_a.include?(scope)
  end

  def attunements_by_user
    @attunements_by_user ||= (
      user_ids = orphan_candidate_user_ids
      shared = SharedSpell.where(user_id: user_ids).pluck(:spell_id, :user_id)
      enabled = Spell.active.enabled.where.not(attunement: [nil, ""])
      enabled = enabled.where(user_id: user_ids).or(enabled.where(id: shared.map(&:first)))
      attunements = enabled.pluck(:id, :user_id, :attunement)
      by_id = attunements.to_h { |id, _owner, attunement| [id, attunement] }
      grouped = attunements.group_by { |_id, owner, _attunement| owner }.transform_values { |rows| rows.map(&:last) }
      shared.each { |spell_id, shared_user_id|
        next unless by_id.key?(spell_id)

        (grouped[shared_user_id] ||= []) << by_id[spell_id]
      }
      grouped
    )
  end

  def lookout_scopes_by_user
    @lookout_scopes_by_user ||= (
      rows = Lookout.active.where(user_id: orphan_candidate_user_ids).distinct.pluck(:user_id, :invoked_scope)
      rows.group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
    )
  end

  def orphan_candidate_user_ids
    @orphan_candidate_user_ids ||= (
      scope = InvocationShape.where(last_seen_at: (now - ORPHAN_WINDOW)..)
      scope = scope.where(user_id: user.id) if view_scope == :mine
      scope.distinct.pluck(:user_id)
    )
  end
end
