# == Schema Information
#
# Table name: archetypes
#
#  id         :bigint           not null, primary key
#  definition :jsonb            not null
#  kind       :integer          default("standard"), not null
#  name       :text             not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#

# A type a person defines for Arcana: traits, enchantments, signs, shifts,
# timers and methods. An `enchantment`-kind archetype is the same thing with
# exactly one enchantment, whose getters read `.form` rather than
# `.<enchantment>_form`.
class Archetype < ApplicationRecord
  belongs_to :user
  has_many :instances, dependent: :destroy

  enum :kind, { standard: 0, enchantment: 1 }

  validates :name, presence: true, format: {
    with:    /\A[A-Z][A-Za-z0-9]*\z/,
    message: "starts with a capital letter and holds only letters and digits",
  }
  validate :name_is_not_taken
  validate :definition_is_valid
  validate :instances_stay_valid, unless: :new_record?

  before_validation :normalize_definition
  after_save :save_instance_definitions
  after_save :refresh_reads_instances
  after_save_commit :settle_instances

  def self.named(user, name)
    where(user: user).find_by("lower(name) = ?", name.to_s.downcase)
  end

  def spec
    ::Enchantments::Definition.new(definition, kind: kind.to_sym)
  end

  # A rename or a removal in the editor reaches each instance's own signs and
  # timers too (Archetypes::Rename, Archetypes::Prune), so they keep reading
  # what they read before. Saved with the archetype, or not at all.
  def edit_instances
    @instance_definitions = instances.index_with { |object| yield(object.definition) }
  end

  private

  def instance_definitions
    @instance_definitions || instances.index_with(&:definition)
  end

  def normalize_definition
    self.definition = ::Enchantments::Definition.normalize(definition || {}, kind: kind&.to_sym || :standard)
  end

  def name_is_not_taken
    return if name.blank?

    taken = "::Arcana::Runes::#{name}".safe_constantize ||
      name.in?(::Enchantments::RESERVED_CLASSES) ||
      ::Arcana::Casting.taken_class_names.include?(name)
    errors.add(:name, "is already taken by an Arcana class") if taken
  end

  def definition_is_valid
    ::Enchantments::Definition.new(definition, kind: kind&.to_sym || :standard).errors.each { |message|
      errors.add(:definition, message)
    }
  end

  # Each instance's own signs and timers have to hold together with the
  # archetype as it is about to be saved.
  def instances_stay_valid
    return if errors.any?

    instance_definitions.each { |object, extension|
      extension = ::Enchantments::Definition.normalize(extension, kind: :extension)
      merged = ::Enchantments::Definition.merge(definition, extension)
      spec = ::Enchantments::Definition.new(merged, kind: kind&.to_sym || :standard)
      spec.errors.each { |message| errors.add(:definition, "#{object.name}: #{message}") }
    }
  end

  def save_instance_definitions
    return if @instance_definitions.nil?

    @instance_definitions.each { |object, extension|
      extension = ::Enchantments::Definition.normalize(extension, kind: :extension)
      next if extension == object.definition

      object.definition = extension
      object.save!(validate: false)
    }
    @instance_definitions = nil
  end

  def refresh_reads_instances
    instances.find_each(&:refresh_reads_instances!)
  end

  # Instances catch up with the archetype as it now stands: new enchantments
  # start, and timers and wake-ups are worked out again from the new
  # definition. Detached from the edit's interaction: archetypes aren't
  # dispellable, so a dispel of the edit must leave the instances matching the
  # archetype it kept.
  def settle_instances
    ::Interaction.detached {
      instances.find_each { |object| ::Enchantments::Engine.new(object).settle! }
    }
  end
end
