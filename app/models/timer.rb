# == Schema Information
#
# Table name: timers
#
#  id                  :bigint           not null, primary key
#  archived_at         :datetime
#  callbacks           :jsonb            not null
#  color               :text
#  confirmed_at        :datetime
#  dial_config         :jsonb            not null
#  dial_step_index     :integer          default(0), not null
#  disabled            :boolean          default(FALSE), not null
#  duration_ms         :bigint
#  end_at              :datetime
#  fire_jid            :string
#  fire_scheduled_for  :datetime
#  fired_at            :datetime
#  height              :integer          default(0), not null
#  kind                :integer          default("countdown"), not null
#  max_value           :integer
#  metadata            :jsonb            not null
#  min_value           :integer
#  name                :text             default(""), not null
#  paused_at           :datetime
#  paused_remaining_ms :bigint
#  pos_x               :integer          default(0), not null
#  pos_y               :integer          default(0), not null
#  repeat              :boolean          default(FALSE), not null
#  repeat_count        :integer          default(0), not null
#  require_confirm_tap :boolean          default(FALSE), not null
#  reset_value         :integer          default(0), not null
#  started_at          :datetime
#  step                :integer          default(1), not null
#  value               :integer          default(0), not null
#  width               :integer          default(0), not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  section_id          :integer
#  timer_page_id       :bigint
#  user_id             :bigint           not null
#
class Timer < ApplicationRecord
  include Dispellable

  # The fire job is rescheduled from the times after a dispel, and where a timer
  # sits on its hearth is layout rather than anything it did.
  dispellable label: ->(timer) { "#{timer.name.presence || "the"} timer" },
    ignore: [:fire_jid, :fire_scheduled_for, :pos_x, :pos_y, :width, :height]

  KINDS = { countdown: 0, counter: 1, dial: 2 }.freeze
  enum :kind, KINDS

  # Same palette the FE renderer uses. Mirrored here so spawns that come
  # in via the server-rendered Quick form (no client JS in the loop)
  # still get a stable persisted color instead of a null that the FE
  # would re-derive per render.
  AUTOGEN_COLORS = %w[
    #388bfd #a371f7 #db61a2 #f0883e
    #e3b341 #3fb950 #34d0e0 #ff7b72
  ].freeze

  belongs_to :user
  belongs_to :timer_page, optional: true
  has_many :share_tokens, class_name: "TimerShareToken", dependent: :destroy

  # A deleted timer broadcasts nothing of its own, and a Live Activity or an
  # alarm on a phone would otherwise run on to zero and ring.
  after_destroy_commit {
    if AppDevice.active.exists?
      rings_at = end_at.iso8601 if running? && end_at&.future?
      AppTimerPushWorker.perform_async(id, "destroyed", user_id, name, rings_at)
    end
  }

  scope :live,    -> { where(archived_at: nil) }
  scope :running, -> { live.where.not(started_at: nil).where(paused_at: nil) }
  # Home's timers and those on the person's own pages — never the familiar's.
  scope :listed,  -> { where(timer_page_id: nil).or(where(timer_page_id: TimerPage.listed.select(:id))) }
  # Board order: pos_y DESC means HIGHER values display first. New
  # timers are stamped with max+1 on create, so they naturally land at
  # the top of the board with zero writes to existing rows. id DESC is
  # the tiebreaker so two timers with the same pos_y still order newest-
  # first (e.g. before any drag has assigned non-zero positions).
  scope :ordered, -> { order(pos_y: :desc, pos_x: :asc, id: :desc) }

  validates :duration_ms, presence: true, numericality: { greater_than: 0 }, if: :countdown?
  validate  :min_le_max_when_set, if: :counter?

  before_validation :assign_random_color,    on: :create
  before_validation :assign_next_board_slot, on: :create

  # =========================
  # Countdown lifecycle
  # =========================

  def start!(at: Time.current, preserve_repeat_count: false)
    return unless countdown?

    transaction do
      duration_secs = duration_ms / 1000.0
      attrs = {
        started_at:          at,
        paused_at:           nil,
        paused_remaining_ms: nil,
        end_at:              at + duration_secs.seconds,
        fired_at:            nil,
        confirmed_at:        nil,
      }
      attrs[:repeat_count] = 0 unless preserve_repeat_count
      assign_attributes(attrs)
      save!
      reschedule_fire!
      reschedule_countdown_callbacks!
    end
  end

  # `at` is when the tap happened, for one a wall tablet queued while it had no
  # connection: the timer stops with what was left then. Never in the future.
  def pause!(at: Time.current)
    return unless countdown? && running?
    # Nothing left to hold. A spent countdown is one waiting on its fire, and
    # pausing it stores zero remaining — which `resume!` then turns into a timer
    # that starts and ends in the same microsecond, reschedules a fire for a
    # moment already past, and can be re-armed at zero forever. Prod timer 93
    # sat in the corner doing exactly that, ringing at a tap meant to dismiss it.
    return if remaining_ms.to_i.zero?

    at = [[at, Time.current].min, started_at].compact.max
    transaction do
      remaining = [((end_at - at) * 1000).to_i, 0].max
      assign_attributes(
        paused_at:           at,
        paused_remaining_ms: remaining,
        started_at:          nil,
        end_at:              nil,
      )
      save!
      cancel_fire!
      cancel_countdown_callbacks!
    end
  end

  # `at` as for pause!: the countdown runs on from when the tap happened.
  def resume!(at: Time.current)
    return unless countdown? && paused?

    transaction do
      now = [[at, Time.current].min, paused_at].compact.max
      assign_attributes(
        started_at:          now,
        paused_at:           nil,
        end_at:              now + (paused_remaining_ms / 1000.0).seconds,
        paused_remaining_ms: nil,
      )
      save!
      reschedule_fire!
      reschedule_countdown_callbacks!
    end
  end

  # Changes how long is left without changing the timer's length, so the ring
  # stays full until the time left drops below the length. A paused timer stays
  # paused; a running one, or one that has already rung, runs on from now. A
  # timer that was never started has no time left to change.
  def change_remaining!(remaining_ms, at: Time.current)
    return unless countdown? && (started_at || paused_at)

    remaining = [remaining_ms.to_i, 1000].max
    transaction do
      if paused?
        update!(paused_remaining_ms: remaining)
      else
        now = [at, Time.current].min
        update!(
          started_at:   started_at || now,
          end_at:       now + (remaining / 1000.0).seconds,
          fired_at:     nil,
          confirmed_at: nil,
        )
        reschedule_fire!
        reschedule_countdown_callbacks!
      end
    end
  end

  def reset!
    transaction do
      cancel_fire!
      cancel_countdown_callbacks!
      case kind.to_sym
      when :countdown
        update!(
          started_at: nil, paused_at: nil, paused_remaining_ms: nil,
          end_at: nil, fired_at: nil, confirmed_at: nil, repeat_count: 0
        )
      when :counter
        update!(value: reset_value)
      when :dial
        update!(dial_step_index: 0)
      end
    end
  end

  def running?
    countdown? && started_at.present? && paused_at.nil?
  end

  def paused?
    countdown? && paused_at.present?
  end

  def fired?
    fired_at.present?
  end

  # Server-authoritative current remaining (ms) — clients trust this on reconcile.
  def remaining_ms
    return nil unless countdown?
    return paused_remaining_ms if paused?
    return duration_ms unless running?

    [((end_at - Time.current) * 1000).to_i, 0].max
  end

  # =========================
  # Counter / Dial
  # =========================

  # `by` counts STEPS — the ± buttons and chain callbacks send ±1 and the
  # timer's own `step` scales it. `amount` is a RAW delta that lands
  # exactly as given: the bulk-adjust sheet sends a total the person
  # typed ("+18"), and "set value to 61" sends the gap to 61. Neither
  # means "18 steps", so neither may be multiplied by `step`.
  def apply_increment!(by: 1, amount: nil)
    return unless counter?

    # Min/max are display-bounded only — the value is free to go past
    # either bound and the ring just clamps visually on the client.
    delta = amount.nil? ? by.to_i * step : amount.to_i
    direction = delta <=> 0
    new_value = value + delta
    update!(value: new_value)
    # :counter_change fires ONCE per adjustment, carrying where the
    # counter landed. A bulk amount jumps: a `counter_reaches` clause for
    # a value the jump passed over does not match, because the counter
    # was never at it.
    fire_callbacks!(event: :counter_change, context: { value: new_value, direction: direction })
    maybe_fire_counter_event!(direction: direction)
  end

  def advance_dial!(by: 1)
    return unless dial?

    total = dial_step_count
    return if total.zero?

    new_index = (dial_step_index + by.to_i) % total
    crossed_zero = new_index < dial_step_index && by.to_i.positive?
    update!(dial_step_index: new_index)

    # :dial_step fires for EVERY advance; :complete only on revolution wrap.
    # The context hash carries the current section/sub name so callback
    # `when` clauses with `section`/`sub` filters can narrow the match.
    step = current_dial_step
    fire_callbacks!(event: :dial_step, context: step) if step
    fire_callbacks!(event: :complete, context: step) if crossed_zero
  end

  # Move a dial to the first step that belongs to the section whose name
  # matches `name` (case-insensitive). Used by chain `op: goto` so one
  # dial can park another at a named position rather than counting
  # increments. No-op if the section isn't found — keeps misconfigured
  # callbacks silent rather than blowing up the trigger that fired them.
  def goto_dial_section!(name)
    return unless dial?

    target = String(name).strip
    return if target.empty?

    cfg = (dial_config || {}).deep_symbolize_keys
    sections = Array(cfg[:sections])
    idx = 0
    sections.each_with_index do |sec, i|
      if sec[:name].to_s.casecmp?(target)
        update!(dial_step_index: idx)
        # Mirror advance_dial!'s contract — landing on a step should let
        # that step's own :dial_step callbacks fire (e.g. cascading dials).
        fire_callbacks!(event: :dial_step, context: current_dial_step)
        return
      end
      idx += Array(sec[:subs]).any? ? sec[:subs].length : 1
    end
  end

  # Resolves the dial's current position to { section_name:, sub_name: }.
  # Used as match-context for fire_callbacks! and as the goto landing.
  def current_dial_step
    return nil unless dial?

    cfg = (dial_config || {}).deep_symbolize_keys
    sections = Array(cfg[:sections])
    return nil if sections.empty?

    cursor = 0
    sections.each do |sec|
      subs = Array(sec[:subs])
      span = subs.any? ? subs.length : 1
      if dial_step_index < cursor + span
        return {
          section_name: sec[:name].to_s,
          sub_name:     subs.any? ? subs[dial_step_index - cursor].to_s : nil,
        }
      end
      cursor += span
    end
    nil
  end

  # =========================
  # Sidekiq scheduling
  # =========================

  def reschedule_fire!
    cancel_fire!
    return unless countdown? && end_at

    new_jid = TimerFireWorker.perform_at(end_at, id)
    update_columns(fire_jid: new_jid, fire_scheduled_for: end_at)
  end

  def cancel_fire!
    current_jid = fire_jid
    return if current_jid.blank?

    job = ::Sidekiq::ScheduledSet.new.find { |j| j.jid == current_jid && j.klass == "TimerFireWorker" }
    job&.delete
    update_columns(fire_jid: nil, fire_scheduled_for: nil)
  rescue StandardError => e
    Rails.logger.warn("Timer##{id} cancel_fire! failed: #{e.message}")
  end

  # Schedule a Sidekiq job for each non-sound `countdown_at` callback so
  # mid-countdown push/arcana/chain triggers fire even if no client is open
  # at that moment. Sound thens are skipped — the page ticker plays
  # those locally for tight latency (and a closed page has no speaker).
  def reschedule_countdown_callbacks!
    cancel_countdown_callbacks!
    return unless countdown? && end_at

    Array(callbacks).each do |raw|
      cb = normalize_callback(raw)
      next unless cb && cb.dig(:when, :type).to_s == "countdown_at"
      next if cb.dig(:then, :type).to_s == "sound"

      remaining_ms = cb.dig(:when, :remaining_ms).to_i
      next unless remaining_ms.positive?

      fire_at = end_at - (remaining_ms / 1000.0).seconds
      next if fire_at <= Time.current

      TimerCallbackWorker.perform_at(fire_at, id, cb[:id].to_s)
    end
  end

  # Sweeps the Sidekiq ScheduledSet for any TimerCallbackWorker jobs
  # tied to this timer and deletes them. Matches `cancel_fire!`'s
  # pattern; we don't track jids separately because callbacks change
  # often and a sweep is correct under any edit/pause sequence.
  def cancel_countdown_callbacks!
    ::Sidekiq::ScheduledSet.new.each do |job|
      next unless job.klass == "TimerCallbackWorker"
      next unless Array(job.args).first == id

      job.delete
    end
  rescue StandardError => e
    Rails.logger.warn("Timer##{id} cancel_countdown_callbacks! failed: #{e.message}")
  end

  # =========================
  # Fire + callbacks
  # =========================

  # The key a timer's end is claimed under (see OnceKey). The tablet that rang
  # it and the server's own fire both claim it, so whichever arrives second runs
  # nothing: the end's push, spells and chains happen once.
  def end_key(ended_at=end_at)
    "timer-ended:#{id}:#{ended_at.to_i}"
  end

  # The wall tablet that started this timer. It makes the Home Assistant calls
  # the timer ends with, from the home network, so the server leaves those to it.
  def acting_device
    metadata.to_h["acting_device"].presence
  end

  # Marks the timer fired and, for whoever claims its end first, runs what it
  # ends with. True when this call ran them. `at` is when it ended, for an end
  # reported late by the tablet that rang it; `skip` names the callback types
  # that tablet already did.
  def fire_and_maybe_repeat!(at: nil, skip: [])
    ran = OnceKey.claim(end_key)
    # Clear the fire bookkeeping immediately so the row reflects "job
    # has run, nothing scheduled" — without this, fire_jid would keep
    # pointing at a long-gone Sidekiq job, making it ambiguous whether
    # the timer is still waiting to fire.
    update_columns(
      fired_at:           at || Time.current,
      fire_jid:           nil,
      fire_scheduled_for: nil,
    )
    skipped = Array(skip).map(&:to_s)
    skipped << "hass" if acting_device
    fire_callbacks!(event: :complete, at: at, skip: skipped) if ran
    # Pick up anything a chain mutated on this same row via a separate
    # AR instance (e.g. a `then: { chain, op: enable }` pointing at the
    # firing timer itself). Without the reload the trailing broadcast
    # would ship pre-chain state.
    reload

    # The CLIENT drives the restart of repeating timers — it detects the
    # fire (either locally when remaining hits zero, or via this :fired
    # broadcast) and immediately POSTs /start, which is idempotent and
    # robust regardless of whether Sidekiq is running. Doing the restart
    # server-side here led to: (a) the client sitting in a fired state
    # while waiting for a broadcast that never arrived if Sidekiq was
    # down; (b) a race between worker-restart and client-restart causing
    # double-starts. Callbacks have already fired above; the client
    # restart is purely a lifecycle reset.
    broadcast(reason: :fired)
    ran
  end

  # Confirm = the user acknowledged the fired state. Fires the :confirm
  # callbacks once, then RETURNS THE TIMER TO ITS NEUTRAL STARTING
  # STATE so the card visual drops out of the red/pulsing "needs
  # attention" treatment. Without this clear, the renderer's
  # `fired = fired_at && !confirmed_at` check stays false but
  # `started_at` was still populated, leaving the card stuck showing
  # "tap to pause" against an expired end_at.
  def confirm!
    return if confirmed_at.present? && started_at.nil?

    # A phone can confirm an end the moment it rings locally, before the
    # scheduled fire job has run. Clearing end_at first would make that job
    # quit, so the end's callbacks and the familiar's card would never happen.
    # OnceKey keeps the job from running the end a second time.
    if end_at&.past? && fired_at.nil?
      TimerFireWorker.new.perform(id)
      reload
    end

    fire_callbacks!(event: :confirm)
    update!(
      confirmed_at:        Time.current,
      fired_at:            nil,
      started_at:          nil,
      end_at:              nil,
      paused_at:           nil,
      paused_remaining_ms: nil,
      repeat_count:        0,
    )
    broadcast(reason: :confirmed)
  end

  # =========================
  # Callback model: each callback is one (when, then) pair.
  #
  #   { id:, when: { type:, ...args }, then: { type:, ...args } }
  #
  # `fire_callbacks!(event:, context:)` is the dispatcher: it walks every
  # callback, evaluates whether its `when` clause matches the current
  # event+context, and if so invokes `dispatch_then(then_clause)`. This
  # keeps the trigger side (when something happens) decoupled from the
  # action side (what to do), so any pairing is expressible.
  #
  # Legacy callbacks (`event:`, `type:` at top level, flat fields) are
  # adapted on read by `normalize_callback` — no DB migration needed.
  # The dev conversion script `lib/scripts/convert_timer_callbacks.rb`
  # rewrites them in place so the editor always sees the new shape.
  # =========================

  # `at` is when the event happened, for one handled late; `skip` names then
  # types to leave out, because something else already did them.
  def fire_callbacks!(event:, context: nil, at: nil, skip: [])
    ctx = context || {}
    Array(callbacks).each do |raw|
      cb = normalize_callback(raw)
      next unless cb
      next unless when_matches?(cb[:when], event, ctx)
      next if skip.include?(cb.dig(:then, :type).to_s)

      dispatch_then(cb[:then], at: at)
    end
  end

  # Worker-entry. Used by TimerCallbackWorker to fire ONE specific
  # callback (looked up by id) when a scheduled mid-countdown trigger
  # comes due. Sound thens are skipped server-side — the client's
  # ticker handles those for tight latency.
  def fire_callback_by_id!(callback_id)
    raw = Array(callbacks).find { |c| (c.is_a?(Hash) ? c["id"] || c[:id] : nil).to_s == callback_id.to_s }
    return unless raw

    cb = normalize_callback(raw)
    return unless cb
    return if cb.dig(:then, :type).to_s == "sound"

    dispatch_then(cb[:then])
  end

  # Converts ANY callback shape (new or legacy) to:
  #   { id:, when: { type:, ...args }, then: { type:, ...args } }
  # Returns nil if the callback can't be interpreted at all.
  def normalize_callback(raw)
    cb = raw.deep_symbolize_keys
    return cb.slice(:id, :when, :then) if cb[:when].is_a?(Hash) && cb[:then].is_a?(Hash)

    event = cb[:event].to_s
    type  = cb[:type].to_s

    when_clause =
      case event
      when "step"
        { type: "dial_step", section: cb[:match_section].to_s, sub: cb[:match_sub].to_s }
      when "confirm"
        { type: "confirm" }
      else
        { type: "complete" }
      end

    then_clause =
      case type
      when "push"
        { type: "push", title: cb[:title].to_s, body: cb[:body].to_s }
      when "sound"
        { type: "sound", chime: cb[:chime].to_s.presence || "soft", cadence: cb[:cadence].to_s.presence || "once" }
      when "arcana"
        { type: "arcana", invoke: cb[:invoke].to_s }
      when "chain"
        chain = { type: "chain", target_timer_id: cb[:target_timer_id], op: cb[:op].to_s.presence || "start" }
        chain[:by]      = cb[:by] if cb[:by].present?
        chain[:section] = cb[:goto_section].to_s if cb[:goto_section].present?
        chain
      else
        return nil
      end

    { id: cb[:id], when: when_clause, then: then_clause }
  end

  def when_matches?(when_clause, event, context)
    w = (when_clause || {}).deep_symbolize_keys

    case w[:type].to_s
    when "complete"
      event.to_s == "complete"
    when "confirm"
      event.to_s == "confirm"
    when "dial_step"
      return false unless event.to_s == "dial_step"

      section = w[:section].to_s.strip
      sub     = w[:sub].to_s.strip
      return false if section.present? && !context[:section_name].to_s.casecmp?(section)
      return false if sub.present?     && !context[:sub_name].to_s.casecmp?(sub)

      true
    when "counter_reaches"
      return false unless event.to_s == "counter_change"

      target_value = w[:value]
      return false if target_value.nil?
      return false unless context[:value].to_i == target_value.to_i

      case w[:direction].to_s
      when "increasing" then context[:direction].to_i.positive?
      when "decreasing" then context[:direction].to_i.negative?
      else                   true
      end
    when "countdown_at"
      # Scheduled separately; the worker fires this callback directly
      # via fire_callback_by_id! rather than going through the generic
      # event bus, so when_matches? never gets called for it.
      false
    else
      false
    end
  end

  # Takes the `then` as a hash, or as keywords (`dispatch_then(type: :push)`).
  # `at` is when the timer ended, for a chained start reported late.
  def dispatch_then(then_clause=nil, at: nil, **keywords)
    t = (then_clause || keywords).deep_symbolize_keys

    case t[:type].to_s
    when "push"
      WebPushNotifications.send_to(
        user,
        {
          title: t[:title].to_s.presence || name.presence || "Timer",
          body:  t[:body].to_s.presence  || "Time's up",
          tag:   "timer-#{id}",
          sound: alert_sound,
          icon:  "/assets/favicon/android-chrome-192x192.png",
          data:  { url: notification_url, timer_id: id },
        }.compact,
        channel: :timers,
      )
    when "sound"
      # Client-only. The page's ticker / fire detection plays the chime
      # locally; server never produces audio.
      nil
    when "hass"
      # A Home Assistant service call. A timer started on a wall tablet has it
      # made by that tablet, on the home network; this is the server's way, for
      # a timer started anywhere else.
      call_hass(t)
    when "arcana"
      scope = t[:invoke].to_s
      return if scope.blank?

      ::Arcana.invoke(user, scope.to_sym, { timer_id: id, name: name }, auth: :invoke)
    when "chain"
      # Chains accept either `target_timer_id` (most precise) OR
      # `target_timer_name` (case-insensitive name match). The name
      # variant lets spell authors write callbacks before the target
      # exists — e.g. a setup script that creates "Swarm" later — and
      # also survives recreate cycles where the row id changes but
      # the name stays put. Id wins when both are present.
      target =
        if t[:target_timer_id].present?
          user.timers.find_by(id: t[:target_timer_id])
        elsif t[:target_timer_name].present?
          user.timers.where("timers.name ILIKE ?", t[:target_timer_name].to_s).first
        end
      return unless target

      # When the chain points at THIS row, route through `self`. Without
      # this, the chain mutates a separate AR instance and `self`'s
      # in-memory copy stays stale — the controller's subsequent
      # `broadcast_timer` / response then carries the pre-chain state,
      # and the FE (which applies broadcasts in order, last-write-wins
      # via force:true) ends up showing the stale view. Specifically:
      # Phase's `phase-disable-swarm` chain targets Phase itself, and
      # Swarm's `swarm-disable` chain targets Swarm itself — both routes
      # were silently producing the wrong UI until the user reloaded.
      target = self if target.id == id

      case t[:op].to_s
      when "start"     then target.start!(at: at || Time.current)
      when "pause"     then target.pause!
      when "resume"    then target.resume!
      when "reset"     then target.reset!
      when "increment"
        if target.dial? then target.advance_dial!(by: t[:by] || 1)
        elsif target.counter? then target.apply_increment!(by: t[:by] || 1)
        end
      when "goto"
        target.goto_dial_section!(t[:section]) if target.dial?
      when "disable"         then target.update!(disabled: true)
      when "enable"          then target.update!(disabled: false)
      when "toggle_disabled" then target.update!(disabled: !target.disabled)
      end
      target.broadcast(reason: :chained)
    end
  end

  # The chimes the Timers page can play (timers/audio.js CHIMES); the phone app
  # carries a recording of each, rendered by ios/familiar/bin/sounds.
  CHIMES = %i[soft bell ding beep chime].freeze
  # How often the page repeats a chime, by the recording that matches it. A
  # minute's gap can't repeat inside one notification, so it rings once.
  CADENCE_SOUNDS = { "1s": :"1s", "10s": :"10s" }.freeze

  # The sound file the phone app rings this timer with, so it sounds the way it
  # does on the page: the familiar's cry for its own timers, otherwise the chime and
  # cadence of the timer's own sound callback. Nil when the page plays nothing.
  def alert_sound
    return :familiar_alarm if ::Familiar::Timers.familiar_timer?(user, self)

    sound = Array(callbacks).filter_map { |raw| normalize_callback(raw) }.find { |cb|
      cb.dig(:when, :type).to_s == "complete" && cb.dig(:then, :type).to_s == "sound"
    }
    return if sound.nil?

    chime = sound.dig(:then, :chime).to_s.to_sym
    chime = :soft unless CHIMES.include?(chime)
    cadence = CADENCE_SOUNDS.fetch(sound.dig(:then, :cadence).to_s.to_sym, :once)
    :"timer_#{chime}_#{cadence}"
  end

  def notification_url
    timer_page&.slug && !timer_page.familiar? ? "/timers/page/#{timer_page.slug}" : "/timers"
  end

  # Broadcasts to owner-side MonitorChannel only. Public share viewers
  # reconcile via HTTP polling (`/t/:token/sync`) since ActionCable
  # rejects unauthenticated connections in this app.
  #
  # Includes the timer's serialized state inline so receivers can apply
  # it directly without a follow-up /sync round-trip — same payload
  # shape as the controller's `broadcast_timer` helper.
  # A familiar's timer placed on a hearth also reaches the household, whose shared
  # hearths may be showing it.
  def broadcast(reason:, extra: {})
    payload = {
      id:        :timers,
      channel:   :timers,
      timestamp: Time.current.to_i,
      data:      {
        reason:    reason,
        timer_id:  id,
        timer:     TimerSerializer.new(self, viewer: user).as_json,
        server_ts: Time.current.iso8601(3),
      }.merge(extra),
    }
    Familiar::Timers.audience(self).each { |member| MonitorChannel.broadcast_to(member, payload) }
    AppTimerPushWorker.perform_async(id, reason.to_s) if countdown? && AppDevice.active.exists?
  end

  private

  def call_hass(then_clause)
    domain = then_clause[:domain].to_s
    service = then_clause[:service].to_s
    return if domain !~ /\A[a-z_]+\z/ || service !~ /\A[a-z_]+\z/

    base, headers = ::Dispel::Devices::Hass.connection(user)
    return if base.nil?

    ::RestClient.post("#{base}/api/services/#{domain}/#{service}", then_clause[:data].to_h.to_json, headers)
  rescue StandardError => e
    Rails.logger.warn("Timer##{id} HASS call failed: #{e.message}")
  end

  def dial_step_count
    cfg = (dial_config || {}).deep_symbolize_keys
    sections = Array(cfg[:sections])
    return 0 if sections.empty?

    sections.sum { |sec| Array(sec[:subs]).any? ? sec[:subs].length : 1 }
  end

  def maybe_fire_counter_event!(direction:)
    return if direction.zero?

    # Fire :complete once when the counter EXACTLY hits a bound — useful
    # as a "reached goal" signal. We don't cap the value: the user can
    # keep going past.
    hit_max = max_value.present? && value == max_value && direction.positive?
    hit_min = min_value.present? && value == min_value && direction.negative?
    fire_callbacks!(event: :complete) if hit_max || hit_min
  end

  def min_le_max_when_set
    return if min_value.nil? || max_value.nil?

    errors.add(:max_value, "must be greater than or equal to min_value") if max_value < min_value
  end

  # Pick from the palette and persist on create. Done at the model layer
  # so EVERY creation path (server form, JSON API, JS spawn, Arcana) ends up
  # with a stable color — no path can produce a row that lacks one.
  def assign_random_color
    return if color.present?

    self.color = AUTOGEN_COLORS.sample
  end

  # Send new timers to the FRONT of their page's board. With the
  # `ordered` scope sorting pos_y DESC, max+1 puts the new row above
  # everything else without touching existing rows — no cascading
  # writes. pos_y=0 (DB default) is the sentinel for "unassigned";
  # drag-reorder writes positive ranks, so 0 always means new.
  def assign_next_board_slot
    return unless pos_y.to_i.zero?
    return unless user_id

    siblings = self.class.live.where(user_id: user_id, timer_page_id: timer_page_id)
    self.pos_y = siblings.maximum(:pos_y).to_i + 1
  end
end
