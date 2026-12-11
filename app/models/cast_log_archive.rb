# == Schema Information
#
# Table name: cast_log_archives
#
#  id            :bigint           not null, primary key
#  auth_type     :integer
#  finished_at   :datetime
#  invoked_scope :string
#  started_at    :datetime
#  status        :integer
#  created_at    :datetime         not null
#  auth_type_id  :integer
#  spell_id      :bigint
#  user_id       :bigint
#
class CastLogArchive < ApplicationRecord
  belongs_to :user
  belongs_to :spell, optional: true

  enum :auth_type, ::CastLog.auth_types
  enum :status, ::CastLog.statuses

  scope :finished, -> { where.not(finished_at: nil) }

  def readonly?
    persisted?
  end

  def duration
    return unless finished_at? && started_at?

    finished_at - started_at
  end
end
