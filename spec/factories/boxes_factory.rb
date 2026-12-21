# == Schema Information
#
# Table name: boxes
#
#  id             :bigint           not null
#  data           :jsonb            not null
#  description    :text
#  editor_ids     :bigint           default([]), not null, is an Array
#  empty          :boolean          default(TRUE), not null
#  hierarchy      :text
#  hierarchy_data :jsonb            not null
#  hierarchy_ids  :jsonb            not null
#  icon           :text
#  name           :text             not null
#  notes          :text
#  own_sharing    :boolean          default(FALSE), not null
#  param_key      :text             primary key
#  parent_key     :text
#  sort_order     :integer          not null
#  viewer_ids     :bigint           default([]), not null, is an Array
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  user_id        :bigint           not null
#
FactoryBot.define do
  factory :box do
    user
    sequence(:name) { |n| "Box #{n}" }
  end
end
