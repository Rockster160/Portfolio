# == Schema Information
#
# Table name: jil_objects
#
#  id           :bigint           not null, primary key
#  data         :jsonb            not null
#  definition   :jsonb            not null
#  name         :text             not null
#  watches      :text             default([]), not null, is an Array
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  jil_class_id :bigint           not null
#  user_id      :bigint           not null
#

# One instance of a JilClass, by name. `data` holds where each machine is,
# what each check last said, the values changed from their defaults and the
# timers that are armed. `definition` holds checks and timers that belong to
# this instance alone, such as ones that read another instance's state.
#
# `watches` lists the other instances its checks read, so a change to one of
# those finds every instance that has to look again in a single indexed query.
class JilObject < ApplicationRecord
  include Undoable

  # Every change goes through StateMachines::Engine, which works out the
  # states, checks, timers and wake-up together, so an undo puts the whole of
  # `data` back. The wake-up trigger it moved is undoable on its own row.
  undoable label: ->(object) { object.name }, only: [:data]

  belongs_to :user
  belongs_to :jil_class

  validates :name, presence: true, format: {
    with:    /\A[A-Za-z][A-Za-z0-9_]*\z/,
    message: "starts with a letter and holds only letters, digits and underscores",
  }
  validates :name, uniqueness: { scope: :user_id, case_sensitive: false }
  validate :definition_is_valid

  before_validation :normalize_definition
  before_save :assign_watches

  scope :watching, ->(name) { where("? = ANY(watches)", name.to_s) }

  def self.named(user, name)
    where(user: user).find_by("lower(name) = ?", name.to_s.downcase)
  end

  # The class's definition with this instance's own checks and timers laid
  # over it.
  def spec
    ::StateMachines::Definition.new(
      ::StateMachines::Definition.merge(jil_class.definition, definition),
      kind: jil_class.kind.to_sym,
    )
  end

  def class_name
    jil_class.name
  end

  def refresh_watches!
    assign_watches
    update_column(:watches, watches) if watches_changed?
  end

  def state_of(machine)
    data.dig("states", machine.to_s, "state")
  end

  def check_value?(check)
    data.dig("checks", check.to_s, "value") == true
  end

  private

  def normalize_definition
    self.definition = ::StateMachines::Definition.normalize(definition || {}, kind: :extension)
  end

  def definition_is_valid
    return if jil_class.nil?

    (spec.errors + spec.instance_errors).each { |message| errors.add(:definition, message) }
  end

  def assign_watches
    self.watches = jil_class.present? ? spec.watched_instances.map(&:downcase) : []
  end
end
