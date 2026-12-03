# == Schema Information
#
# Table name: reading_keys
#
#  id              :bigint           not null, primary key
#  key             :text             not null
#  kind            :integer          not null
#  name            :text
#  unit            :text
#  writer_type     :string
#  written_at      :datetime
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  open_reading_id :bigint
#  user_id         :bigint           not null
#  writer_id       :bigint
#
# Indexes
#
#  index_reading_keys_on_user_id_and_key         (user_id,key) UNIQUE
#  index_reading_keys_on_user_id_and_key_prefix  (user_id,key text_pattern_ops)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#

class ReadingKey < ApplicationRecord
  belongs_to :user
  belongs_to :open_reading, class_name: "Reading", optional: true
  # The last task or API key that wrote here, so the settings page can say
  # where a key's values come from.
  belongs_to :writer, polymorphic: true, optional: true
  has_many :readings, dependent: :delete_all

  # Lowercase words joined by dots. Dots are what make a prefix a group, so
  # anything else in a segment would make `tesla.tire` and `tesla-tire` two
  # unrelated keys that look like one.
  FORMAT = /\A[a-z0-9_]+(\.[a-z0-9_]+)*\z/

  # Fixed by the first value written, so a task that starts sending "85%"
  # fails instead of quietly turning a line of numbers into a list of labels.
  # Booleans are stored as 1/0 in `number` so they chart beside numbers.
  enum :kind, { number: 0, boolean: 1, state: 2, point: 3 }, prefix: :kind

  validates :key, presence: true, format: { with: FORMAT }, uniqueness: { scope: :user_id }

  scope :ordered, -> { order(:key) }

  def self.valid_key?(key)
    key.to_s.match?(FORMAT)
  end

  # The key itself and everything beneath it: `tesla.tire_pressure` is all four
  # tires. A prefix that is a key in its own right is included.
  def self.under(prefix)
    prefix = prefix.to_s.strip.delete_suffix(".")
    nested = "#{sanitize_sql_like(prefix)}.%"
    where(key: prefix).or(where("reading_keys.key LIKE ?", nested))
  end

  def under?(prefix)
    key == prefix || key.start_with?("#{prefix}.")
  end

  def rule
    ::ReadingRule.governing(user, key)
  end

  def label
    name.presence || key
  end
end
