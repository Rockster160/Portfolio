# == Schema Information
#
# Table name: spells
#
#  id               :bigint           not null, primary key
#  archived_at      :datetime
#  attunement       :text
#  cast_note        :text
#  code             :text
#  description      :text
#  enabled          :boolean          default(TRUE)
#  familiar_enabled :boolean          default(FALSE), not null
#  last_cast_at     :datetime
#  last_status      :integer
#  name             :text
#  next_cast_at     :datetime
#  prophecy         :text
#  short_key        :text
#  sort_order       :integer
#  tree_order       :integer
#  uuid             :uuid
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  tome_id          :bigint
#  user_id          :bigint
#
FactoryBot.define do
  factory :spell do
    user
    sequence(:name) { |n| "Spell #{n}" }
    attunement { "incant:noop" }
    code { "// noop" }
    enabled { true }
  end

  factory :cast_log do
    spell
    user { spell&.user || association(:user) }
    status { :success }
    started_at { Time.current }
    finished_at { started_at }
  end

  factory :invocation_shape do
    user
    sequence(:scope) { |n| "scope#{n}" }
    keys { ["action"] }
    sample { { "action" => "String" } }
    observed_values { {} }
    seen_count { 1 }
    last_seen_at { Time.current }
  end
end
