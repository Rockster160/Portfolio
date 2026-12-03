# == Schema Information
#
# Table name: readings
#
#  id             :bigint           not null, primary key
#  count          :integer          default(1), not null
#  last_seen_at   :datetime         not null
#  lat            :decimal(, )
#  lng            :decimal(, )
#  number         :decimal(, )
#  recorded_at    :datetime         not null
#  text           :text
#  created_at     :datetime         not null
#  reading_key_id :bigint           not null
#
# Indexes
#
#  index_readings_on_reading_key_id_and_recorded_at  (reading_key_id,recorded_at)
#
# Foreign Keys
#
#  fk_rails_...  (reading_key_id => reading_keys.id)
#

class Reading < ApplicationRecord
  belongs_to :reading_key

  scope :chronological, -> { order(:recorded_at, :id) }
  # Rows whose span touches the window, so a value held since before it began
  # still counts as being there.
  scope :overlapping, ->(range) {
    where(last_seen_at: range.first..).where(recorded_at: ..range.last)
  }

  delegate :key, :kind, to: :reading_key

  def value
    case reading_key.kind.to_sym
    when :number then number&.to_f
    when :boolean then number.to_i == 1
    when :state then text
    when :point then [lat.to_f, lng.to_f]
    end
  end

  # What a chart plots: a boolean is 1 or 0, and a state or a point has no
  # height at all.
  def plotted
    case reading_key.kind.to_sym
    when :number, :boolean then number.to_f
    end
  end

  def to_h
    {
      key:          key,
      value:        value,
      recorded_at:  recorded_at,
      last_seen_at: last_seen_at,
      count:        count,
    }
  end
end
