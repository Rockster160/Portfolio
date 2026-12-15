# == Schema Information
#
# Table name: companies
#
#  id         :bigint           not null, primary key
#  code       :text             not null
#  name       :text             not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#

# A client that invoices go to. Its code is settled when it's made, so a later
# company never changes an earlier one's invoice numbers.
class Company < ApplicationRecord
  belongs_to :user
  has_many :invoices, dependent: :restrict_with_error

  before_validation :assign_code, on: :create

  validates :name, :code, presence: true
  validates :name, uniqueness: { scope: :user_id, case_sensitive: false }

  normalizes :name, with: ->(name) { name.squish }

  def self.named(name)
    find_by("lower(name) = ?", name.to_s.squish.downcase)
  end

  # The company by that name, or a new one when nobody by that name is there yet.
  def self.for_name(user, name)
    return if name.to_s.squish.blank?

    user.companies.named(name) || user.companies.new(name: name)
  end

  private

  def assign_code
    return if code.present? || name.blank?

    taken = Company.where(user_id: user_id).pluck(:code)
    base = initials
    self.code = base
    suffix = 1
    self.code = "#{base}#{suffix += 1}" while taken.include?(code)
  end

  # "Agent Boost Marketing" is ABM; a one-word name gives its first three letters.
  def initials
    words = name.to_s.scan(/[[:alnum:]]+/)
    letters = words.many? ? words.map(&:first).join : words.first.to_s[0, 3]
    letters.upcase
  end
end
