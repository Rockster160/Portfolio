# == Schema Information
#
# Table name: sections
#
#  id         :bigint           not null, primary key
#  color      :text             not null
#  name       :text             not null
#  sort_order :integer          not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  list_id    :bigint           not null
#
class Section < ApplicationRecord
  attr_accessor :do_not_broadcast

  belongs_to :list

  has_many :list_items, dependent: :nullify

  scope :ordered, -> { order("sections.sort_order DESC") }
  scope :where_soft_name, ->(name) {
    soft_name = name.to_s.gsub(/[^\w\s\d]/, "").downcase.squish
    next none if soft_name.blank?

    where(
      "LOWER(TRIM(REGEXP_REPLACE(REGEXP_REPLACE(name, '[^\\w\\s\\d]', '', 'g'), '\\s+', ' ', 'g'))) = ?",
      soft_name,
    )
  }

  # The section a placement said out loud means: the one with that exact name,
  # else the one whose every word was said, so "high priority" is the High
  # section. When several fit, the one accounting for the most words wins, so
  # "very high priority" is Very High rather than High; a tie is no match.
  def self.spoken(name)
    exact = where_soft_name(name).first
    return exact if exact

    said = soft_words(name)
    return if said.empty?

    fits = all.to_a.filter_map { |section|
      words = soft_words(section.name)
      [section, words.size] if words.any? && (words - said).empty?
    }
    most = fits.map(&:last).max
    best = fits.select { |_section, size| size == most }
    best.one? ? best.first.first : nil
  end

  def self.soft_words(name)
    name.to_s.gsub(/[^\w\s\d]/, "").downcase.split
  end

  before_save :set_sort_order
  after_commit :broadcast_commit

  validates :name, presence: true
  validates :color, presence: true

  def contrast_color
    ColorGenerator.contrast_text_color_on_background(color)
  end

  private

  def set_sort_order
    self.sort_order ||= list.max_sort_order + 1
  end

  # Through List#broadcast! rather than a third copy of it. That is the only
  # place that resets the memoized collections before reading them, and a
  # snapshot built anywhere else can serialize the list as it was before this
  # very save.
  def broadcast_commit
    return if do_not_broadcast

    list.broadcast!
  end
end
