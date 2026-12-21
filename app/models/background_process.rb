# == Schema Information
#
# Table name: background_processes
#
#  id           :bigint           not null, primary key
#  current      :integer
#  detail       :string
#  finished_at  :datetime
#  heartbeat_at :datetime         not null
#  key          :string           not null
#  links        :jsonb            not null
#  metadata     :jsonb            not null
#  name         :string           not null
#  source       :string
#  started_at   :datetime         not null
#  state        :integer          default("running"), not null
#  total        :integer
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  user_id      :bigint           not null
#
class BackgroundProcess < ApplicationRecord
  # The person whose hero shows it. Never another user's — the strip is a
  # window onto their own machinery.
  belongs_to :user

  # A deploy's own chip coming or going moves the build alerts, which leave a
  # handoff's deploy to it while it is up. In the same batch as the write, so
  # the deploy's chip and the handoff's stepping aside reach the strip as one
  # change.
  after_save -> { BuildAlerts.refresh!(user) }, if: -> { key == BuildAlerts::DEPLOY_KEY }

  # `waiting` is the one worth having: the Mac fills in an application until it
  # hits a question it cannot answer, and a chip that still reads "running"
  # there says the opposite of what is true. `failed` stays on screen instead
  # of vanishing, because a run that died is the thing most worth seeing.
  # `info` is news about work going on without them - a PR approved and
  # queued - which ranks below anything waiting and, like waiting, never goes
  # stale, since nothing heartbeats a state.
  enum :state, { running: 0, waiting: 1, failed: 2, finished: 3, info: 4 }, default: :running

  # Lowercase, no dots and no slashes: it travels in a URL path, and a dot
  # there is a format suffix. Colons are the convention for nesting
  # ("jobhunt:line", "mail:triage:51716") and are left alone by routing.
  KEY_RX = /\A[a-z0-9][a-z0-9_:-]{0,60}\z/

  # No heartbeat for this long and the chip says so rather than going on
  # claiming progress. Nothing is cleared automatically: a stuck process is
  # exactly what the person asked to be able to see, and clearing it is theirs.
  STALE_AFTER = 15.minutes

  # The FIRST link is where a tap goes. The rest are stored and reachable
  # through the API, but the chip is one line - it has room for a destination,
  # not for a row of them - so a caller that wants a link tapped puts it first.
  MAX_LINKS = 4

  # THE CHIP IS A CORNER OF A SCREEN, NOT A LINE IN A LOG.
  #
  # It sits over the familiar, and the whole point of it is that it is visible. So
  # the text is cut HERE rather than trusted to the callers or left to CSS: a
  # reporter three repos away writing "Left Fieldwire by Hilti filled but not
  # sent — 2 required fields came back empty" has no idea how wide the hero is,
  # and an ellipsis in the middle of a name that was never going to fit is a
  # worse answer than a name chosen to.
  #
  # The name is the WHOLE chip and gets 20. The detail is not drawn at all - it
  # is the chip's hover title, and the place a caller can say more without
  # spending a pixel on it.
  MAX_NAME = 20
  MAX_DETAIL = 32

  # Absolute http(s) or a path on this site, and nothing else. These arrive
  # from scripts and end up in `window.open`, so `javascript:` has to be
  # impossible rather than unlikely.
  LINK_RX = %r{\A(?:https?://|/)}i

  # Work that CLAIMS to be moving drops off the strip eventually. A laptop that
  # slept through the night leaves a chip that will never be updated again, and
  # a day later it is not news. The row stays for history.
  #
  # `waiting` and `failed` are exempt, and that is not an oversight. Both are
  # states a caller deliberately put the chip into, neither will ever heartbeat
  # again, and both are waiting on a PERSON - so ageing one out would silently
  # throw away the thing he was meant to come back to. They go when he clears
  # them, or when the work reports itself alive again. `info` is exempt too: it
  # is a state its caller clears when the state ends.
  FORGET_AFTER = 24.hours

  PARKED = %i[waiting failed info].freeze

  # A chip can stand for a STATE somebody is in rather than work going on (Arcana's
  # `Familiar.miniOmen`). Those may carry a colour, sit at the front of the strip,
  # and invoke Arcana when the person taps their ×, so clearing the chip is
  # also the way out of whatever it stands for. A second invocation, `tap`, runs
  # on a tap of the chip itself, for one with something to do there rather than
  # somewhere to go. Named colours are the ones worth
  # having on a dark hero; a hex is taken as given.
  COLORS = {
    "green"  => "#3fb950",
    "blue"   => "#58a6ff",
    "purple" => "#bc8cff",
    "amber"  => "#d29922",
    "red"    => "#f85149",
  }.freeze
  HEX_RX = /\A#\h{6}\z/

  # The only attributes a report may set. Everything else on the row - who it
  # belongs to, when it started, when it was last heard from - is the server's.
  WRITABLE = %i[name state detail current total links source metadata].freeze

  validates :key, presence: true, format: { with: KEY_RX }
  validates :name, presence: true

  # Accepts what a caller would naturally write: a bare url, a list of them, or
  # a list of {label:, url:}. An entry with no usable url is DROPPED rather
  # than stored as a pill that goes nowhere when it is tapped.
  def links=(value)
    super(self.class.normalize_links(value))
  end

  def name=(value)
    super(value.to_s.strip.truncate(MAX_NAME))
  end

  def detail=(value)
    super(value.presence && value.to_s.strip.truncate(MAX_DETAIL))
  end

  # Only what the strip and the × know how to use is kept, so a caller can't
  # park arbitrary data on a chip. Merged onto what is there, so a step that
  # says nothing about the colour keeps it.
  def metadata=(value)
    given = value.to_h.stringify_keys
    kept = {
      "color"    => self.class.color_for(given["color"]),
      "pinned"   => (given["pinned"] == true || given["pinned"].to_s == "true" if given.key?("pinned")),
      "invoke"   => given["invoke"].to_s.strip.presence,
      "data"     => hash_for(given["data"]),
      "tap"      => given["tap"].to_s.strip.presence,
      "tap_data" => hash_for(given["tap_data"]),
      "owner_id" => given["owner_id"].presence&.to_i,
      "expect"   => (given["expect"].to_i if given["expect"].to_i.positive?),
    }.compact
    super((self[:metadata] || {}).merge(kept))
  end

  def hash_for(value)
    value.to_h.stringify_keys.presence if value.respond_to?(:to_h)
  end

  def self.color_for(value)
    color = value.to_s.strip.downcase
    COLORS[color] || (color if color.match?(HEX_RX))
  end

  # The person let go of it by hand. A chip raised with an invocation invokes it, as
  # whoever's spell raised it, so the state it stands for can end with it.
  # Clearing it from code (`Familiar.clearMiniOmen`, a script finishing) is not
  # this, and fires nothing.
  def dismissed!(by:)
    fire(metadata["invoke"], metadata["data"], "dismissed_by" => by&.username)
  end

  # A tap on the chip itself, for one raised with `tap`. Returns whether there
  # was anything to fire.
  def tapped!(by:)
    fire(metadata["tap"], metadata["tap_data"], "tapped_by" => by&.username)
  end

  def tappable?
    metadata["tap"].present?
  end

  # How many runs of the same key a timed chip learns its length from.
  TIMED_FROM = 5
  # A past run longer than this many times the caller's guess never finished
  # on its own: it was left up and cleared by whatever came next, so its length
  # says nothing about how long the work takes.
  TIMED_OUTLIER = 2

  # Seconds a timed chip is expected to run, for a bar that fills over that
  # long: the slowest of this key's last few runs, and never less than the
  # caller's own guess. A bar that runs out early sits nearly full and says
  # nothing, so it is sized for a slow run rather than a typical one. Nil for a
  # chip that isn't timed.
  def expected_seconds
    return if metadata["expect"].blank?

    @expected_seconds ||= (
      guess = metadata["expect"].to_i
      past = self.class.where(user_id: user_id, key: key).where.not(id: id)
      past = past.where.not(finished_at: nil).order(id: :desc).limit(TIMED_FROM)
      took = past.map { |row| (row.finished_at - row.started_at).round }
      [guess, *took.select { |seconds| seconds <= guess * TIMED_OUTLIER }].max
    )
  end

  def fire(scope, data, extra)
    return false if scope.blank?

    owner = ::User.find_by(id: metadata["owner_id"]) || user
    ::Arcana.invoke(owner, scope, data.to_h.merge("key" => key, **extra), auth: :invoke)
    true
  rescue StandardError => e
    Rails.logger.warn("[BackgroundProcess] #{key} invoking #{scope} failed: #{e.class}: #{e.message}")
    false
  end

  def self.normalize_links(value)
    Array.wrap(value).filter_map { |entry|
      entry = { url: entry } if entry.is_a?(String)
      entry = entry.respond_to?(:to_h) ? entry.to_h.symbolize_keys : {}
      url = entry[:url].to_s.strip
      next unless url.match?(LINK_RX)

      { "label" => link_label(entry[:label], url), "url" => url }
    }.uniq { |link| link["url"] }.first(MAX_LINKS)
  end

  # An unlabelled link is labelled by where it goes, which beats a row of
  # pills all reading "Open".
  def self.link_label(given, url)
    label = given.to_s.strip
    return label.truncate(24) if label.present?

    host = begin
      URI.parse(url).host
    rescue URI::InvalidURIError
      nil
    end
    host.present? ? host.delete_prefix("www.") : url.split("?").first.truncate(24)
  end

  scope :live, -> { where(finished_at: nil) }
  scope :recent, -> { where(state: PARKED).or(where(heartbeat_at: FORGET_AFTER.ago..)) }

  # What the hero shows: still going, and heard from this side of yesterday.
  # Oldest first, so a long-running process keeps its place in the stack while
  # short ones come and go beneath it.
  def self.live_for(user)
    where(user: user).live.recent.order(:started_at, :id)
  end

  def self.live_find(user, key)
    where(user: user, key: key.to_s).live.order(:id).last
  end

  # The upsert behind every write endpoint. Only the attributes actually named
  # are applied: a caller reporting `current` alone must not blank the name it
  # set when it started, and one reporting a step must not reset the count.
  #
  # `heartbeat_at` moves on every report even when nothing else changed, which
  # is the difference between a process that is quiet and one that is stuck.
  def self.report!(user:, key:, **attrs)
    batch(user) { write!(user: user, key: key, **attrs) }
  end

  # ONE CHANGE TO THE STRIP, HOWEVER MANY ROWS IT TOUCHES.
  #
  # Everything written to a person's chips inside the block lands in one
  # transaction and reaches the strip as one broadcast. Something moving from
  # one chip to another - a build alert's step changing - is a chip going and
  # a chip coming, and sent as two messages the strip would show both for a
  # moment, or neither, depending on which came first. Batched, it repaints
  # once, with the new one in the old one's place.
  #
  # The person's chips are locked for the length of it, so two of these at
  # once (a Mini report and a webhook) can't interleave: the second works from
  # what the first left. A batch inside a batch joins it.
  def self.batch(user, &)
    pending = Thread.current[:background_batch]
    return join_batch(pending, user, &) if pending

    begin
      pending = Thread.current[:background_batch] = {}
      result = transaction { join_batch(pending, user, &) }
    ensure
      Thread.current[:background_batch] = nil
    end
    pending.each_value { |changed| broadcast_together(changed.values) }
    result
  end

  def self.join_batch(pending, user)
    unless pending.key?(user.id)
      connection.execute("SELECT pg_advisory_xact_lock(#{BATCH_LOCK}, #{user.id.to_i})")
      pending[user.id] = {}
    end
    yield
  end

  # The advisory lock space a person's chips are locked in, next to their id.
  BATCH_LOCK = 7_301

  # One change goes as it always has; several go as one `batch`, which the
  # strip applies before it repaints. A row cleared there carries its
  # `finished_at`, which is what takes it off.
  def self.broadcast_together(changed)
    return if changed.empty?

    reason, process = changed.first
    return process.broadcast_now(reason: reason) if changed.one?

    MonitorChannel.broadcast_to(process.user, {
      id:        :background,
      channel:   :background,
      timestamp: Time.current.to_i,
      data:      {
        reason:    :batch,
        processes: changed.map { |_reason, row| row.serialize },
      },
    })
  end

  def self.write!(user:, key:, **attrs)
    process = live_find(user, key)
    attrs = attrs.compact
    # `url:` is the one-link shorthand, and the thing a caller with one link
    # writes without being told to. An explicit `links:` wins.
    single = attrs.delete(:url)
    attrs[:links] = single if single.present? && attrs[:links].blank?
    if process.nil?
      process = new(user: user, key: key.to_s, name: attrs[:name].presence || key.to_s)
      process.started_at = Time.current
    end

    process.assign_attributes(attrs.slice(*WRITABLE))
    process.heartbeat_at = Time.current

    # FINISHING IS NOT GOING AWAY, and conflating the two meant the strip could
    # only ever say that something still needed doing. A report of `finished`
    # used to stamp `finished_at` and broadcast `cleared`, so the outcome - the
    # part worth seeing - was the one thing it never showed.
    #
    # `finished_at` belongs to `finish!`: the × on the chip, and a caller asking
    # for the row to be cleared. A REPORTED `finished` settles the chip in place
    # instead, as the last thing it says, and it ages out with every other quiet
    # row after FORGET_AFTER rather than being swept up on arrival.
    process.save!
    process.broadcast(reason: process.finished? ? :settled : :reported)
    process
  end

  # Clearing is idempotent and says which branch it took, so a script that
  # cannot tell a timeout from a success can call it twice and a person
  # watching the log can tell the difference.
  def self.clear!(user:, key:)
    batch(user) {
      process = live_find(user, key)
      process&.finish!
      process
    }
  end

  # What in-Rails callers use. A chip is a nicety; it must never be the reason
  # a worker fails, and a worker that reports its own progress would otherwise
  # gain a new way to die that the work itself never had.
  #
  # The bang versions stay strict, because the endpoint's caller is a script
  # that wants to be told its report was rejected.
  def self.note(user:, key:, **attrs)
    report!(user: user, key: key, **attrs)
  rescue StandardError => e
    Rails.logger.warn("[BackgroundProcess] #{key} report failed: #{e.class}: #{e.message}")
    nil
  end

  def self.clear(user:, key:)
    clear!(user: user, key: key)
  rescue StandardError => e
    Rails.logger.warn("[BackgroundProcess] #{key} clear failed: #{e.class}: #{e.message}")
    nil
  end

  def finish!
    self.class.batch(user) {
      update!(state: :finished, finished_at: Time.current, heartbeat_at: Time.current)
      broadcast(reason: :cleared)
    }
  end

  # Nothing heard for a while. Only ever asked of work that claims to be
  # moving — `waiting` is stalled on purpose and `failed` has already said so.
  def stale?
    running? && heartbeat_at.present? && heartbeat_at < STALE_AFTER.ago
  end

  def serialize
    {
      id:           id,
      key:          key,
      name:         name,
      state:        state,
      detail:       detail,
      current:      current,
      total:        total,
      links:        links,
      source:       source,
      color:        metadata["color"],
      pinned:       metadata["pinned"] == true,
      tappable:     tappable?,
      expected:     expected_seconds,
      stale:        stale?,
      started_at:   started_at&.iso8601(3),
      heartbeat_at: heartbeat_at&.iso8601(3),
      finished_at:  finished_at&.iso8601(3),
    }
  end

  # Same shape as the timer chips next to it: one envelope per change, and the
  # strip reconciles rather than refetching. Inside a batch it waits for the
  # rest of the batch, keyed so a chip changed twice goes once, as it ended.
  def broadcast(reason:)
    pending = Thread.current[:background_batch]&.dig(user_id)
    return broadcast_now(reason: reason) if pending.nil?

    pending[key] = [reason, self]
  end

  def broadcast_now(reason:)
    MonitorChannel.broadcast_to(user, {
      id:        :background,
      channel:   :background,
      timestamp: Time.current.to_i,
      data:      {
        reason:     reason,
        process_id: id,
        process:    serialize,
      },
    })
  end
end
