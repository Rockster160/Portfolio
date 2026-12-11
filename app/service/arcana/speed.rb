# How long a person's spells took over a window, measured against how long the
# same spells have taken before, in two shapes:
#
#   spikes   - the window was slow next to the four weeks before it: most of
#              its runs (the median), or one run far past the usual worst
#   creeping - a weekly median that has risen week after week, which no
#              single day shows because each day is only a little worse than
#              the one before it
#
# Every spell is measured against itself, never against a fixed limit: a spell
# that waits on a timer is slow on purpose and stays that way, and only a
# change in its own numbers means anything.
#
# One aggregate over WEEKS of history plus the window, across `cast_logs` and
# `cast_log_archives` both, since the hot table only keeps 30 days
# (CastLogArchiveWorker::RETENTION). Cancelled runs are left out: they stop
# early and would read as fast.
class Arcana::Speed
  WEEKS = 8
  # The weeks closest to the window that a spike is measured against.
  SPIKE_BASELINE_WEEKS = 4
  # A week with fewer runs than this has a median that is mostly chance.
  MIN_WEEK_RUNS = 3
  # Fewer weeks than this with enough runs and there is no baseline to speak of.
  MIN_WEEKS = 2

  # The window's median has to be this many times the usual one AND this much
  # slower in plain time, so a 20ms spell going to 45ms isn't a spike.
  SPIKE_FACTOR = 2
  SPIKE_MIN_MS = 250
  # One run this many times past the usual 95th percentile, and this far past
  # it in plain time, is an outlier worth naming even on an ordinary day.
  OUTLIER_FACTOR = 3
  OUTLIER_MIN_MS = 1_000

  # A creep needs this many weekly medians to have a shape at all, the newest
  # two at this multiple of the oldest two and this much slower, and most of
  # the steps between weeks going up rather than one jump.
  CREEP_MIN_POINTS = 5
  CREEP_FACTOR = 1.5
  CREEP_MIN_MS = 200
  CREEP_RISING_SHARE = 0.6

  # `weeks` is the weekly medians oldest first, the window's own last when it
  # had enough runs, in milliseconds. `kind` is :median or :outlier for a spike,
  # :creep for a creep.
  Finding = Struct.new(:spell_id, :name, :kind, :window, :usual, :weeks, keyword_init: true) {
    def factor = window.to_f / [usual.to_f, 1].max
  }

  attr_reader :user, :span

  def self.call(...) = new(...)

  def initialize(user, span)
    @user = user
    @span = span
  end

  def spikes
    @spikes ||= worst_first(by_spell.filter_map { |spell_id, buckets| spike_for(spell_id, buckets) })
  end

  def creeping
    @creeping ||= worst_first(by_spell.filter_map { |spell_id, buckets| creep_for(spell_id, buckets) })
  end

  private

  def worst_first(found)
    found.sort_by { |one| -one.factor }
  end

  def spike_for(spell_id, buckets)
    now = buckets[0]
    return if now.nil?

    usual = recent_weeks(buckets).presence
    return if usual.nil? || usual.length < MIN_WEEKS

    usual_median = median(usual.pluck(:p50))
    usual_p95    = median(usual.pluck(:p95))
    if now[:p50] >= SPIKE_FACTOR * usual_median && now[:p50] - usual_median >= SPIKE_MIN_MS
      return finding(spell_id, buckets, kind: :median, window: now[:p50], usual: usual_median)
    end
    return unless now[:max] >= OUTLIER_FACTOR * usual_p95 && now[:max] - usual_p95 >= OUTLIER_MIN_MS

    finding(spell_id, buckets, kind: :outlier, window: now[:max], usual: usual_p95)
  end

  def creep_for(spell_id, buckets)
    points = series(buckets)
    return if points.length < CREEP_MIN_POINTS

    oldest = points.first(2).sum / 2
    newest = points.last(2).sum / 2
    return unless newest >= CREEP_FACTOR * oldest && newest - oldest >= CREEP_MIN_MS

    rises = points.each_cons(2).count { |before, after| after > before }
    return if rises < (CREEP_RISING_SHARE * (points.length - 1)).ceil

    finding(spell_id, buckets, kind: :creep, window: newest, usual: oldest)
  end

  def finding(spell_id, buckets, kind:, window:, usual:)
    Finding.new(
      spell_id: spell_id,
      name:     names[spell_id],
      kind:     kind,
      window:   window,
      usual:    usual,
      weeks:    series(buckets),
    )
  end

  def recent_weeks(buckets)
    weeks = (1..SPIKE_BASELINE_WEEKS).filter_map { |week| buckets[week] }
    weeks.select { |week| week[:runs] >= MIN_WEEK_RUNS }
  end

  # Weekly medians oldest first, then the window's when it ran often enough to
  # have one worth plotting.
  def series(buckets)
    WEEKS.downto(0).filter_map { |week|
      row = buckets[week]
      row[:p50] if row && row[:runs] >= MIN_WEEK_RUNS
    }
  end

  def median(values)
    sorted = values.sort
    middle = sorted.length / 2
    sorted.length.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
  end

  def names
    @names ||= Spell.where(id: by_spell.keys).pluck(:id, :name).to_h
  end

  # { spell_id => { bucket => { runs:, p50:, p95:, max: } } }. Bucket 0 is the
  # window; 1 is the week ending where the window starts, 2 the week before
  # that, out to WEEKS.
  def by_spell
    @by_spell ||= rows.each_with_object(Hash.new { |hash, key| hash[key] = {} }) { |row, out|
      spell_id, bucket, runs, p50, p95, max = row
      out[spell_id.to_i][bucket.to_i] = {
        runs: runs.to_i,
        p50:  p50.to_f,
        p95:  p95.to_f,
        max:  max.to_f,
      }
    }
  end

  def rows
    from = span.first
    runs = [CastLog, CastLogArchive].map { |model| runs_sql(model.table_name) }
    sql  = <<~SQL.squish
      SELECT spell_id,
        CASE WHEN started_at >= CAST(:from AS timestamp) THEN 0
          ELSE CEIL(EXTRACT(EPOCH FROM (CAST(:from AS timestamp) - started_at)) / :week)::int
        END AS bucket,
        COUNT(*),
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY ms),
        PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY ms),
        MAX(ms)
      FROM (#{runs.join(" UNION ALL ")}) AS runs
      GROUP BY 1, 2
    SQL
    binds = {
      from:      from,
      oldest:    from - WEEKS.weeks,
      upto:      span.last,
      week:      1.week.to_i,
      user_id:   user.id,
      cancelled: CastLog.statuses[:cancelled],
    }

    CastLog.connection.select_rows(CastLog.sanitize_sql_array([sql, binds]))
  end

  def runs_sql(table)
    <<~SQL.squish
      SELECT spell_id, started_at, EXTRACT(EPOCH FROM (finished_at - started_at)) * 1000 AS ms
      FROM #{table}
      WHERE user_id = :user_id AND spell_id IS NOT NULL AND finished_at IS NOT NULL
        AND status IS DISTINCT FROM :cancelled
        AND started_at >= :oldest AND started_at <= :upto
    SQL
  end
end
