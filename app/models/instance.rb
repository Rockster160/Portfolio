# == Schema Information
#
# Table name: instances
#
#  id              :bigint           not null, primary key
#  data            :jsonb            not null
#  definition      :jsonb            not null
#  name            :text             not null
#  reads_instances :text             default([]), not null, is an Array
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  archetype_id    :bigint           not null
#  user_id         :bigint           not null
#

# One instance of an Archetype, by name. `data` holds the form each
# enchantment is in, what each sign last said, the traits changed from their
# defaults and the timers that are armed. `definition` holds signs and timers
# that belong to this instance alone, such as ones that read another
# instance's form.
#
# `reads_instances` lists the other instances its signs read, so a change to
# one of those finds every instance that has to look again in a single indexed
# query.
class Instance < ApplicationRecord
  include Dispellable

  # Every change goes through Enchantments::Engine, which works out the
  # forms, signs, timers and wake-up together, so a dispel puts the whole of
  # `data` back. The wake-up vow it moved is dispellable on its own row.
  dispellable label: ->(object) { object.name }, only: [:data]

  belongs_to :user
  belongs_to :archetype

  validates :name, presence: true, format: {
    with:    /\A[A-Za-z][A-Za-z0-9_]*\z/,
    message: "starts with a letter and holds only letters, digits and underscores",
  }
  validates :name, uniqueness: { scope: :user_id, case_sensitive: false }
  validate :definition_is_valid

  before_validation :normalize_definition
  before_save :assign_reads_instances

  scope :reading, ->(name) { where("? = ANY(reads_instances)", name.to_s) }

  def self.named(user, name)
    where(user: user).find_by("lower(name) = ?", name.to_s.downcase)
  end

  # The archetype's definition with this instance's own signs and timers
  # laid over it.
  def spec
    ::Enchantments::Definition.new(
      ::Enchantments::Definition.merge(archetype.definition, definition),
      kind: archetype.kind.to_sym,
    )
  end

  def archetype_name
    archetype.name
  end

  def refresh_reads_instances!
    assign_reads_instances
    update_column(:reads_instances, reads_instances) if reads_instances_changed?
  end

  def form_of(enchantment_name)
    data.dig("forms", enchantment_name.to_s, "form")
  end

  def sign_holds?(sign_name)
    data.dig("signs", sign_name.to_s, "holds") == true
  end

  private

  def normalize_definition
    self.definition = ::Enchantments::Definition.normalize(definition || {}, kind: :extension)
  end

  def definition_is_valid
    return if archetype.nil?

    (spec.errors + spec.instance_errors).each { |message| errors.add(:definition, message) }
  end

  def assign_reads_instances
    self.reads_instances = archetype.present? ? spec.instances_read.map(&:downcase) : []
  end
end
