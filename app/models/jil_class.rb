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

  before_validation :normalize_definition
  after_save :refresh_watches

  def self.named(user, name)
    where(user: user).find_by("lower(name) = ?", name.to_s.downcase)
  end

  def spec
    ::StateMachines::Definition.new(definition, kind: kind.to_sym)
  end

  private

  def normalize_definition
    self.definition = ::StateMachines::Definition.normalize(definition || {}, kind: kind&.to_sym || :standard)
  end

  def name_is_not_a_jil_class
    return if name.blank?
    return unless "::Jil::Methods::#{name}".safe_constantize || name.in?(::StateMachines::RESERVED_CLASSES)

    errors.add(:name, "is already a Jil class")
  end

  def definition_is_valid
    ::StateMachines::Definition.new(definition, kind: kind&.to_sym || :standard).errors.each { |message|
      errors.add(:definition, message)
    }
  end

  def refresh_watches
    jil_objects.find_each(&:refresh_watches!)
  end
end
