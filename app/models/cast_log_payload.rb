# == Schema Information
#
# Table name: cast_log_payloads
#
#  id         :bigint           not null, primary key
#  code       :text
#  ctx        :jsonb
#  input_data :jsonb
#  created_at :datetime         not null
#  updated_at :datetime         not null
#
class CastLogPayload < ApplicationRecord
  has_one :cast_log, foreign_key: :payload_id, inverse_of: :payload, dependent: :nullify
end
