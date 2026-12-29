# == Schema Information
#
# Table name: progress_bars
#
#  id         :bigint           not null, primary key
#  color      :text
#  ends_at    :datetime
#  icon       :text
#  key        :text             not null
#  starts_at  :datetime
#  title      :text             not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#

# A bar a spell put on the phone's Progress widget with `Progress.set`, counting from
# `starts_at` to `ends_at`. Clearing it empties the times and keeps the row, so its name stays
# on the widget's "Show" picker for the next time a spell sets it.
class Progress::Bar < ApplicationRecord
  include Dispellable

  # How long a bar stays past its end with nothing clearing it, for a spell that never says
  # the thing finished.
  SHOWN_PAST_END = 1.hour

  dispellable label: ->(bar) { "#{bar.title} progress bar" }

  belongs_to :user

  validates :key, presence: true, uniqueness: { scope: :user_id }
  validates :title, presence: true

  scope :showing, -> { where.not(starts_at: nil).where(ends_at: SHOWN_PAST_END.ago..) }

  after_commit -> { ::AppPush.reload_widgets_later([user]) }

  def self.normalize_key(name)
    name.to_s.strip.parameterize(separator: "_").presence
  end

  def to_h
    {
      name:      title,
      icon:      icon,
      color:     color,
      starts_at: starts_at,
      ends_at:   ends_at,
    }.compact
  end
end
