# == Schema Information
#
# Table name: jil_classes
#
#  id         :bigint           not null, primary key
#  definition :jsonb            not null
#  kind       :integer          default("standard"), not null
#  name       :text             not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#

# A type a person defines for Jil: values, state machines, checks, events,
# timers and methods. A `machine` is the same thing with exactly one machine,
# whose getters read `.state` rather than `.<machine>_state`.
class JilClass < ApplicationRecord
  belongs_to :user
  has_many :jil_objects, dependent: :destroy

  enum :kind, { standard: 0, machine: 1 }

  validates :name, presence: true, format: {
    with:    /\A[A-Z][A-Za-z0-9]*\z/,
    message: "starts with a capital letter and holds only letters and digits",
  }
  validate :name_is_not_a_jil_class
  validate :definition_is_valid
  validate :instances_stay_valid, unless: :new_record?

  before_validation :normalize_definition
  after_save :save_instance_definitions
  after_save :refresh_watches
  after_save_commit :settle_instances

  def self.named(user, name)
    where(user: user).find_by("lower(name) = ?", name.to_s.downcase)
  end

  def spec
    ::StateMachines::Definition.new(definition, kind: kind.to_sym)
  end

  # A rename or a removal in the editor reaches each instance's own checks and
  # timers too (JilClasses::Rename, JilClasses::Prune), so they keep reading
  # what they read before. Saved with the class, or not at all.
  def edit_instances
    @instance_definitions = jil_objects.index_with { |object| yield(object.definition) }
  end

  private

  def instance_definitions
    @instance_definitions || jil_objects.index_with(&:definition)
  end

  def normalize_definition
    self.definition = ::StateMachines::Definition.normalize(definition || {}, kind: kind&.to_sym || :standard)
  end

  def name_is_not_a_jil_class
    return if name.blank?

    taken = "::Jil::Methods::#{name}".safe_constantize ||
      name.in?(::StateMachines::RESERVED_CLASSES) ||
      ::Jil::Executor.taken_class_names.include?(name)
    errors.add(:name, "is already a Jil class") if taken
  end

  def definition_is_valid
    ::StateMachines::Definition.new(definition, kind: kind&.to_sym || :standard).errors.each { |message|
      errors.add(:definition, message)
    }
  end

  # Each instance's own checks and timers have to hold together with the
  # class as it is about to be saved.
  def instances_stay_valid
    return if errors.any?

    instance_definitions.each { |object, extension|
      extension = ::StateMachines::Definition.normalize(extension, kind: :extension)
      merged = ::StateMachines::Definition.merge(definition, extension)
      spec = ::StateMachines::Definition.new(merged, kind: kind&.to_sym || :standard)
      spec.errors.each { |message| errors.add(:definition, "#{object.name}: #{message}") }
    }
  end

  def save_instance_definitions
    return if @instance_definitions.nil?

    @instance_definitions.each { |object, extension|
      extension = ::StateMachines::Definition.normalize(extension, kind: :extension)
      next if extension == object.definition

      object.definition = extension
      object.save!(validate: false)
    }
    @instance_definitions = nil
  end

  def refresh_watches
    jil_objects.find_each(&:refresh_watches!)
  end

  # Instances catch up with the class as it now stands: new machines start,
  # and timers and wake-ups are worked out again from the new definition.
  # Detached from the edit's interaction: classes aren't undoable, so an undo
  # of the edit must leave the instances matching the class it kept.
  def settle_instances
    ::Interaction.detached {
      jil_objects.find_each { |object| ::StateMachines::Engine.new(object).settle! }
    }
  end
end
