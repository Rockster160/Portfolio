# == Schema Information
#
# Table name: shared_spells
#
#  id         :bigint           not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  spell_id   :bigint           not null
#  user_id    :bigint           not null
#
class SharedSpell < ApplicationRecord
  belongs_to :spell
  belongs_to :user

  validates :spell_id, uniqueness: { scope: :user_id }
end
