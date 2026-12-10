# == Schema Information
#
# Table name: reading_rules
#
#  id         :bigint           not null, primary key
#  maximum    :decimal(, )
#  minimum    :decimal(, )
#  mode       :integer          default("every"), not null
#  pattern    :text             not null
#  spike      :decimal(, )
#  threshold  :decimal(, )
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#

class ReadingRule < ApplicationRecord
  extend ::CoordCalculator

  belongs_to :user

  # `every` rather than `all`, which an enum would turn into a scope that
  # shadows `ReadingRule.all`.
  enum :mode, { every: 0, changed: 1, delta: 2, distance: 3 }, prefix: :mode

  validates :pattern, presence: true, uniqueness: { scope: :user_id }
  validates :pattern, format: { with: ::ReadingKey::FORMAT }, allow_blank: true
  validates :threshold, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :spike, numericality: { greater_than: 0 }, allow_nil: true
  validate :range_in_order

  scope :ordered, -> { order(:pattern) }

  # The rule with the longest pattern that is the key or one of its prefixes.
  # A user has a handful of rules, so they're matched here rather than with a
  # LIKE, where the `_` in a pattern would match any character.
  def self.governing(user, key)
    where(user: user).to_a.select { |rule| rule.covers?(key) }.max_by { |rule| rule.pattern.length }
  end

  def covers?(key)
    key == pattern || key.start_with?("#{pattern}.")
  end

  FEET_PER_METER = 3.28084

  # Whether `value` says nothing new about the open row. A mode that can't
  # apply to the key's kind (a distance on a number) compares for equality
  # instead. A change of exactly the threshold counts as a change.
  def same?(open, value, kind)
    return false if mode_every?

    if mode_delta? && kind.to_sym == :number
      (open.value - value).abs < threshold.to_f
    elsif mode_distance? && kind.to_sym == :point
      meters_between(open.value, value) < threshold.to_f
    else
      open.value == value
    end
  end

  # A number the rule says can't be real, like a humidity of -124%. Only
  # numbers have a range; any other kind is never outside it.
  def outside?(value, kind)
    return false unless kind.to_sym == :number

    (minimum.present? && value < minimum) || (maximum.present? && value > maximum)
  end

  # A number that jumps at least `spike` from `from`, which is held back until
  # another report agrees with it.
  def spike?(from, value, kind)
    return false if spike.blank? || kind.to_sym != :number || from.nil?

    (value - from).abs >= spike
  end

  def label
    [mode_label, range_label, spike_label].compact.join(" · ")
  end

  private

  def mode_label
    case mode.to_sym
    when :every then "Keep every reading"
    when :changed then "Only when it changes"
    when :delta then "When it moves by #{amount(threshold)}"
    when :distance then "When it moves #{amount(threshold)} m"
    end
  end

  def range_label
    if minimum && maximum then "Between #{amount(minimum)} and #{amount(maximum)}"
    elsif minimum then "At least #{amount(minimum)}"
    elsif maximum then "At most #{amount(maximum)}"
    end
  end

  def spike_label
    "Jumps of #{amount(spike)} wait for a second report" if spike
  end

  def amount(number)
    number.to_f.to_s.delete_suffix(".0")
  end

  def range_in_order
    return if minimum.nil? || maximum.nil? || minimum <= maximum

    errors.add(:maximum, "must be at least the minimum")
  end

  # The shared helper answers in feet; thresholds are meters.
  def meters_between(from, to)
    self.class.distance_between(from, to) / FEET_PER_METER
  end
end
