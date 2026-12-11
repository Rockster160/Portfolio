# == Schema Information
#
# Table name: interaction_effects
#
#  id             :bigint           not null, primary key
#  after          :jsonb
#  before         :jsonb
#  kind           :integer          not null
#  label          :text
#  op             :integer          not null
#  target_type    :text             not null
#  created_at     :datetime         not null
#  interaction_id :bigint           not null
#  target_id      :text
#
# One change an interaction made, with what was there before and after.
#
# `record` is a row on a Dispellable model; `device` is the state of something
# in the house or the car, through a Dispel::Devices adapter; `one_way` is
# something that can't be taken back (a print, a text) and is kept only so the
# reply can say so; `descriptor` is a familiar talent's own `revert:` for a model
# that isn't on the allowlist yet, put back through Familiar::Reverter.
class InteractionEffect < ApplicationRecord
  belongs_to :interaction

  enum :kind, { record: 0, device: 1, one_way: 2, descriptor: 3 }
  enum :op, { created: 0, updated: 1, destroyed: 2, written: 3, sent: 4 }, prefix: true

  def title
    label.presence || target_type.to_s.underscore.humanize(capitalize: false)
  end

  def record_class
    klass = target_type.safe_constantize
    klass if ::Dispellable.allowed?(klass)
  end
end
