# == Schema Information
#
# Table name: user_feature_roles
#
#  id              :bigint           not null, primary key
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  feature_role_id :bigint           not null
#  user_id         :bigint           not null
#

class UserFeatureRole < ApplicationRecord
  belongs_to :user
  belongs_to :feature_role

  validates :feature_role_id, uniqueness: { scope: :user_id }

  after_commit { user.refresh_feature_flags! unless user.destroyed? }
end
