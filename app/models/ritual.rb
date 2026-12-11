# == Schema Information
#
# Table name: rituals
#
#  id          :bigint           not null, primary key
#  description :string
#  enabled     :boolean          default(TRUE), not null
#  last_run_at :datetime
#  metadata    :jsonb            not null
#  name        :string           not null
#  position    :integer
#  run_count   :integer          default(0), not null
#  steps       :jsonb            not null
#  tags        :text             default([]), not null, is an Array
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  user_id     :bigint           not null
#

# A named sequence of talent calls the person can run by saying its name.
# `steps` is the same [{ talent_name:, payload: }] shape Familiar::Oracle::Turn hands
# Familiar::ProposalBuilder, so running one is a replay through the ordinary
# proposal path - including the wait gate, which is what makes "power the
# printer on, wait a minute, then preheat" a single word.
class Ritual < ApplicationRecord
  belongs_to :user

  MAX_STEPS = 12

  scope :enabled,  -> { where(enabled: true) }
  scope :ordered,  -> { order(Arel.sql("LOWER(name) ASC")) }
  scope :pinned,   -> { where.not(position: nil).order(:position, :id) }

  # A ritual sits on a hearth as a "tap to fire" circle beside the chores, when
  # it shares a group with that hearth — `tagged`, `tag_names` and write-time
  # normalization of the `tags` array all come from the concern.
  include GroupTaggable

  # The ritual buttons a hearth is responsible for: the enabled rituals in ANY of its
  # groups, pinned ones first (so the grid order carries over), then by name.
  scope :for_hearth, ->(tags) {
    enabled.tagged(tags).order(Arel.sql("position ASC NULLS LAST, LOWER(name) ASC"))
  }

  # What the Quick grid and the wall tablet show: everything that's switched on,
  # pinned ones first in the order they were dragged into, then the rest by name.
  #
  # Pinning PROMOTES rather than admits. It used to be the gate, and that made
  # saving a ritual two steps — you'd save one, go looking for it in Quick, and
  # find an empty panel telling you to go star it somewhere you weren't. A
  # ritual you bothered to save is one you want to tap; the star is for putting
  # the three you reach for daily at the front.
  scope :for_quick, -> { enabled.order(Arel.sql("position ASC NULLS LAST, LOWER(name) ASC")) }

  # The wall tablet takes only the starred ones, and that's about space rather
  # than principle. Quick is a popover you open, scan and dismiss, so carrying
  # everything costs nothing. The kiosk is a fixed pad with room for a handful
  # of big targets, and filling it with every ritual ever saved buries the
  # three you walk up and press. There the star IS the gate.
  scope :for_kiosk, -> { enabled.pinned }

  def pinned?
    position.present?
  end

  # Values the ritual is GIVEN each time it runs - "sleep timer 30" hands it
  # minutes = 30 - which a step reaches as `{{minutes}}`, the same way it
  # reaches an answer an earlier step collected.
  def inputs
    Array(metadata.to_h["inputs"]).map(&:to_s)
  end

  validates :name, presence: true, length: { maximum: 80 }
  validates :description, length: { maximum: 300 }
  validate  :steps_are_runnable

  # Steps carry the ARGUMENTS the person's request became, never the ids a
  # talent's confirm resolved them to. Familiar::Rituals.sanitize_steps strips the
  # resolved keys on the way in; this is the guard that they stayed off.
  def self.step(talent_name, payload)
    { "talent_name" => talent_name.to_s, "payload" => (payload || {}).transform_keys(&:to_s) }
  end

  # The markers ProposalBuilder.create takes. Symbol keys because that's the
  # shape Turn#build_proposals produces for a live call.
  def markers
    Array(steps).filter_map { |raw|
      talent = Familiar::Talents[raw["talent_name"]]
      next nil if talent.nil?

      { talent_name: raw["talent_name"].to_sym, payload: (raw["payload"] || {}).transform_keys(&:to_sym) }
    }
  end

  # One line per step, for the rituals index Familiar reads and for the panel.
  # Deliberately the talent name plus its most identifying argument rather than a
  # rendered label: labels call into `confirm`, which hits the database, and
  # this runs for every ritual on every context build.
  def summary
    Array(steps).map { |raw| self.class.step_phrase(raw) }
  end

  # The arguments a step's phrase names it by, first one present wins.
  PHRASE_ARGS = %w[name chore item command message title].freeze

  def self.step_phrase(raw)
    talent = raw["talent_name"].to_s
    args = raw["payload"] || {}
    # A wait is the one step whose talent name says nothing useful, and it's the
    # step people most want to see in a list - "wait 1 min" is the difference
    # between reading a ritual and decoding it.
    return wait_phrase(args) if talent == "set_timer"

    detail = args.values_at(*PHRASE_ARGS).find(&:present?)
    phrase = detail.present? ? "#{talent.tr("_", " ")}: #{detail}" : talent.tr("_", " ")
    times  = args[Familiar::Talents::COUNT_ARG.to_s].to_i
    # How MANY times is half of what a step does, and leaving it off made a
    # ritual lie about itself: "cup water" saved as three waters read back as
    # a single "complete chore: 8oz Water", so the one thing worth checking was
    # the one thing not shown.
    times > 1 ? "#{phrase} ×#{times}" : phrase
  end

  def self.wait_phrase(args)
    secs  = args["seconds"].to_i.nonzero? || (args["minutes"].to_i * 60)
    spell = secs >= 60 && (secs % 60).zero? ? "#{secs / 60} min" : "#{secs} sec"
    args["then_continue"] ? "wait #{spell}" : "set a #{spell} timer"
  end

  def touch_run!
    update_columns(run_count: run_count + 1, last_run_at: Time.current, updated_at: Time.current)
  end

  # A monitor key makes the button LIVE, the same way the Fae, Whisper and list
  # spell buttons are: a spell on `monitor::<key>` broadcasts `text` and
  # `color`, and the pad paints whatever comes back rather than the saved name.
  # The wall then tells the truth about state it doesn't own — a lamp somebody
  # turned off with a scene, a door that opened — instead of showing a label
  # that was only correct when the ritual was saved.
  #
  # Presentational only. The tap still runs the ritual's own steps; this is
  # what the button SAYS, never what it does. A ritual without one paints its
  # name, which is every ritual today.
  def monitor
    key = metadata.is_a?(Hash) ? metadata["monitor"] : nil
    key.to_s.strip.presence
  end

  def serialize_for_client
    {
      id:          id,
      name:        name,
      monitor:     monitor,
      description: description,
      enabled:     enabled,
      tags:        tags,
      steps:       Array(steps),
      summary:     summary,
      step_rows:   step_rows,
      run_count:   run_count,
      last_run_at: last_run_at&.iso8601,
      position:    position,
    }
  end

  # How a ritual draws on a chore hearth: a stateless "tap to fire" circle
  # beside the chore circles. It carries only what a cell paints from and fires
  # with — no ring, no progress, no skip/undo, because a ritual has no
  # occurrence to settle. `kind` is the discriminator the hearth's client branches
  # on; `short_name` mirrors the chore field the cell reads for its title and
  # its first-letter icon fallback.
  def hearth_item
    {
      kind:        :ritual,
      id:          id,
      name:        name,
      short_name:  name,
      run_count:   run_count,
      last_run_at: last_run_at&.iso8601,
    }.merge(Familiar::HearthIcon.fields(hearth_icon))
  end

  # An optional glyph for the hearth circle, stored on the ritual as
  # `metadata["icon"]` — an emoji, a Tabler `ti-…` name, or an image URL. The
  # hearth's cell reads the same `icon`/`icon_kind` pair a chore does (see
  # ChoreSerializer#icon_kind); without one it falls back to the first letter of
  # the name, as it always has.
  def hearth_icon
    metadata.is_a?(Hash) ? metadata["icon"].to_s.strip.presence : nil
  end

  # What the editor needs per step, which is more than the summary line: its
  # ORIGINAL index (the only thing the client is allowed to send back), and
  # whether a count applies at all. `countable` is read off the talent rather than
  # guessed - merge_label is what declares repeat semantics, so a step without
  # one gets no stepper instead of a control that silently does nothing.
  def step_rows
    Array(steps).each_with_index.map { |raw, i|
      talent = Familiar::Talents[raw["talent_name"].to_s.presence || "-"]
      {
        index:     i,
        phrase:    self.class.step_phrase(raw),
        count:     (raw["payload"] || {})[Familiar::Talents::COUNT_ARG.to_s].to_i.clamp(1, 999),
        countable: talent.present? && talent[:merge_label].present?,
      }
    }
  end

  private

  # A ritual that can't run is worse than no ritual: it fails silently at the
  # moment they're relying on it. So every step is validated against the live
  # registry when it's SAVED, and a ritual that survives this is runnable.
  def steps_are_runnable
    rows = Array(steps)
    return errors.add(:steps, "needs at least one step") if rows.empty?
    return errors.add(:steps, "is limited to #{MAX_STEPS} steps") if rows.length > MAX_STEPS

    rows.each_with_index { |raw, i| validate_step(raw, i + 1) }
    # Repeated here rather than left to Familiar::Rituals.sanitize, because a
    # dangling `{{name}}` is a ritual that stops halfway through and this is
    # the last gate before it's stored - whichever path it arrived by.
    Familiar::Rituals.check_var_flow!(rows, inputs: inputs) if errors.empty?
  rescue StandardError => e
    errors.add(:steps, e.message)
  end

  def validate_step(raw, position)
    return errors.add(:steps, "step #{position} is malformed") unless raw.is_a?(Hash)

    talent = Familiar::Talents[raw["talent_name"].to_s.presence || "-"]
    return errors.add(:steps, "step #{position}: no talent named #{raw["talent_name"].inspect}") if talent.nil?

    unless Familiar::Talents.ritual_step?(talent)
      return errors.add(:steps, "step #{position}: #{talent[:name]} can't be saved in a ritual")
    end

    payload = (raw["payload"] || {}).transform_keys(&:to_sym)
    _, problems = Familiar::Rituals.validate_step_payload(talent, payload)
    errors.add(:steps, "step #{position} (#{talent[:name]}): #{problems.join("; ")}") if problems.any?
  end
end
