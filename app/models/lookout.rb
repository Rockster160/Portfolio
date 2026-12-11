# == Schema Information
#
# Table name: lookouts
#
#  id              :bigint           not null, primary key
#  attunement      :string
#  body            :text             not null
#  cancelled_at    :datetime
#  condition       :jsonb
#  expires_at      :datetime
#  fired_at        :datetime
#  invoked_scope   :string           not null
#  kind            :string           default("prompt"), not null
#  last_fired_at   :datetime
#  match           :jsonb            not null
#  metadata        :jsonb            not null
#  one_shot        :boolean          default(TRUE), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  conversation_id :bigint           not null
#  notify_user_id  :bigint
#  plan_id         :string
#  user_id         :bigint           not null
#
class Lookout < ApplicationRecord
  belongs_to :user
  belongs_to :conversation
  # When present, the lookout delivers to this person's companion instead of the
  # owner's ("whenever I add to our Agenda, let them know"). Same household.
  belongs_to :notify_user, class_name: "User", optional: true

  # `prompt` seeds a Familiar turn, `reminder` delivers a fixed line, and `action`
  # runs an Arcana spell with no model in the loop at all. That last one exists
  # because "trigger whisper-quiet ten seconds after the doggy door" is not a
  # nudge - nobody is being told anything - and routing it through a turn would
  # put a language model between a sensor and a light at 2am.
  #
  # `timer` starts a countdown. A message in the thread is something you have to
  # be LOOKING at; a timer going off is a noise in the room, and "a 1 second
  # timer every time something lands in the Claude list" is asking for the
  # second one. Familiar answered that ask with a reminder lookout, was told "No. I
  # said set a TIMER", and replied that a timer only runs from now - true of
  # `set_timer`, and the reason this exists.
  #
  # `alarm` rings AT the condition rather than counting down from it. It exists
  # because a one-second `timer` lookout was how that got expressed, and the
  # result read as one: the receipt said "Byte will start a 1 second timer", the
  # reminders list said "starts a 1 sec timer", and the thing that went off
  # announced itself as a timer finishing. What the person asked for was an
  # alarm for when the washer is done, and every surface named the mechanism
  # instead of the thing.
  KINDS = %w[reminder prompt action timer alarm cancel].freeze

  # How long a delayed action may hold. Long enough for "a couple of minutes
  # after", short enough that a queue backed up behind one is a bug rather than
  # a design. Anything longer is a reminder or a schedule, not a reflex.
  MAX_ACTION_DELAY = 15.minutes.to_i

  def action?
    kind.to_s == "action"
  end

  def timer?
    kind.to_s == "timer"
  end

  def alarm?
    kind.to_s == "alarm"
  end

  # A lookout whose whole job is to switch a REMINDER off when something happens.
  #
  # "Check the printer every 30 minutes until the print finishes" is two rules,
  # and only the first of them was expressible: a repeat has a clock-time end
  # (`until_at`) and a date end (`until_on`) and no way to say "until that
  # thing". The `check` conditions are a different question — they decide
  # whether ONE firing speaks, so a print that finished leaves a reminder alive
  # and re-asking every half hour tomorrow.
  #
  # The condition machinery for "when X happens" already existed and is the
  # same one `remind_when` uses; the only thing missing was something for it to
  # switch off.
  def cancels?
    kind.to_s == "cancel"
  end

  def cancels_reminder_id = metadata.to_h["cancels_reminder_id"].presence&.to_i

  # A work/break CYCLE, by the id it carries through every block. Not the timer
  # row: the block running when this fires is the fifth one in the chain, and
  # the one that was running when the lookout was armed is long archived.
  def cancels_cycle_id = metadata.to_h["cancels_cycle"].presence

  # The Arcana scope this lookout invokes, the spell name it was resolved from
  # (for the receipt and the reminders list), and how long to wait first.
  def run_scope = metadata.to_h["run_scope"].to_s.presence
  def run_spell_name = metadata.to_h["run_spell_name"].to_s.presence
  def run_delay = metadata.to_h["run_delay"].to_i.clamp(0, MAX_ACTION_DELAY)

  # A talent call with its arguments, run instead of a bare scope. Same
  # shape as a reminder's `action`, and run the same way.
  def run_calls
    row = metadata.to_h["run_call"]
    return [] unless row.is_a?(Hash) && row["talent"].present? && Familiar::Talents[row["talent"]]

    payload = (row["payload"] || {}).transform_keys(&:to_sym)
    [{ talent_name: row["talent"].to_sym, payload: payload }]
  end

  # A saved ritual, by id, or a sequence written for this one lookout. Either is
  # played through the same runner a ritual tap uses, waits and questions
  # included, so an attunement can start a whole chain rather than one spell.
  def run_ritual_id = metadata.to_h["run_ritual_id"].presence&.to_i
  def run_steps = Array(metadata.to_h["run_steps"])

  def runs_sequence?
    run_ritual_id.present? || run_steps.any?
  end

  # How long the countdown runs each time this trips.
  def timer_seconds = metadata.to_h["timer_seconds"].to_i

  # Posted as a notice banner (Familiar::Notice) instead of a message: the body is
  # rendered as written, with no model turn, and nothing buzzes.
  def banner? = metadata.to_h["banner"] == true

  # The scopes the NAMED conditions use (arrive/depart, chore, event, deploy,
  # agenda). A custom attunement isn't limited to these: it names whatever scope
  # its syntax says, and `::Arcana::Casting.invoke` only ever invokes a scope in the
  # context of the user whose data it is, so there's nothing here to guard.
  NAMED_SCOPES = %w[travel chore_completion event deploy agenda_item].freeze

  # `active` = not terminally fired, not cancelled, not expired. One-shot
  # lookouts set `fired_at` after firing (terminal); repeating lookouts only
  # set `last_fired_at` and stay active until cancelled/expired.
  scope :active, ->(now=Time.current) {
    where(fired_at: nil, cancelled_at: nil)
      .where("expires_at IS NULL OR expires_at > ?", now)
  }

  validates :body,          presence: true, length: { maximum: 500 }
  validates :kind,          inclusion: { in: KINDS }
  validates :invoked_scope, presence: true
  validates :attunement,    presence: true
  validate  :attunement_parses

  # LookoutMatcher bails on any scope no lookout is attuned to, off a cached set. A
  # new lookout on a scope nobody was attuned to has to invalidate that set or it won't
  # fire until the TTL rolls over.
  after_commit :bust_lookout_scope_cache

  # Has a condition at all. A row from before every lookout carried an attunement
  # has none, and can't be edited as one.
  def custom?
    attunement.present?
  end

  # Every lookout is an Arcana attunement, matched by the same code a spell is -
  # nested keys, regex, exclusions, `near()` - so a named condition and a
  # hand-written one can't disagree about what fired.
  def matches?(payload)
    return false if attunement.blank?

    ::Arcana::AttunementMatch.call(attunement, invoked_scope, payload)
  end

  private

  def bust_lookout_scope_cache
    ::Familiar::LookoutMatcher.bust_scope_cache!
  rescue StandardError => e
    Rails.logger.warn("[Lookout] scope cache bust failed: #{e.class}: #{e.message}")
  end

  # An attunement that can't be parsed would sit there matching nothing, which is
  # the one failure a reminder must not have: they'd believe it was set.
  def attunement_parses
    return if attunement.blank?

    # Named first: an attunement can be well-formed, name a real scope and real
    # fields, and still be dead on a notation slip. "isn't an attunement that would
    # ever fire" is true of that and tells whoever wrote it nothing.
    if (fault = ::Arcana::AttunementMatch.fault(attunement))
      return errors.add(:attunement, fault)
    end
    return if ::Arcana::AttunementMatch.valid?(attunement, user: user) && ::Arcana::AttunementMatch.scope_of(attunement) == invoked_scope

    errors.add(:attunement, "isn't an attunement that would ever fire")
  end
end
