# == Schema Information
#
# Table name: list_changes
#
#  id           :bigint           not null, primary key
#  kind         :text             not null
#  payload      :jsonb            not null
#  pressed_at   :datetime
#  result       :text             not null
#  uuid         :uuid             not null
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  list_id      :integer          not null
#  list_item_id :integer
#  user_id      :bigint           not null
#

# One change a page or a phone made to a list, kept so that the same change
# arriving twice is carried out once. The uuid is minted on the device the
# moment the tap happens, and both copies of a change (the page's own send and
# the phone's background upload) carry it.
class ListChange < ApplicationRecord
  belongs_to :user
  belongs_to :list
  belongs_to :list_item, optional: true

  validates :uuid, :kind, :result, presence: true

  def answer
    { uuid: uuid, status: result.to_sym, item_id: list_item_id }
  end
end
