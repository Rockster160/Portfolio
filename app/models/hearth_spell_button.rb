# == Schema Information
#
# Table name: hearth_spell_buttons
#
#  id         :bigint           not null, primary key
#  color      :text
#  icon       :text
#  label      :text             not null
#  sort_order :integer
#  tags       :text             default([]), not null, is an Array
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  spell_id   :bigint           not null
#  user_id    :bigint           not null
#

# A custom hearth button that, on a press, RUNS a spell — the way the old
# Whisper PWA buttons worked: "she was fed", "quiet mode", "play the nap sound",
# "she's gone". The spell is run exactly as tapping it on its own page does, with
# `execute: true` in its input, so a button spell that branches on that flag does
# its thing (and a plain one just runs).
#
# Its own kind rather than a Ritual, because a ritual invokes a SCOPE and
# these spells are attuned to `monitor::…`, which a scope can't reach; and its
# own thing rather than a talent, because it is a hearth control a person
# presses, never something the model reaches for. Grouped by `tag` like the
# chores and credit buttons beside it, so it sits on any hearth watching its
# group, and carries an `icon` the hearth draws (see Familiar::HearthIcon).
#
# Owned by the person whose hearth it is (their spells, their hearth), and the spell
# runs as its own owner on a press, so a shared spell still runs with the right
# account's reach.
class HearthSpellButton < ApplicationRecord
  belongs_to :user
  belongs_to :spell

  # The spell's own name until it's given one.
  before_validation { self.label = spell&.name if label.blank? }
  validates :label, presence: true

  # Grouping: `tagged`, `tag_names` and write-time normalization of the `tags`
  # array all come from the concern.
  include GroupTaggable

  # A hearth's buttons: those in ANY of its groups, in the order they were added.
  scope :for_hearth, ->(tags) { tagged(tags).order(Arel.sql("sort_order ASC NULLS LAST, id ASC")) }

  # How the hearth draws it: a stateless "tap to run" circle, with its own icon
  # and colour. `short_name` mirrors the field a chore cell reads for its title
  # and first-letter fallback, so the client paints it the same way. `monitor`
  # is the tile its spell answers on, when it has one: the hearth listens there
  # and wears the `icon` and `label` the spell says it has right now (a toggle
  # showing what pressing it will do), the way the PWA's tile does.
  # `spell_owner_id` lets that tile's broadcasts through when the spell is one
  # shared with the hearth's owner rather than theirs.
  def hearth_item
    {
      kind:           :spell,
      id:             id,
      name:           label,
      short_name:     label,
      color:          color.presence,
      monitor:        monitor_channel,
      spell_owner_id: spell&.user_id,
    }.merge(Familiar::HearthIcon.fields(icon))
  end

  # `monitor::whisper-btn-home-toggle` answers on `whisper-btn-home-toggle`.
  def monitor_channel
    spell&.attunement.to_s[/\Amonitor::?([\w-]+)\z/, 1]
  end
end
