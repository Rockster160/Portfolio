# A key that can be claimed once, ever. Something that must happen exactly once
# however many times it's asked for - a timer's end handled by both the tablet
# that rang it and the server's own fire, a spell press sent again because its
# answer was lost - claims its key first, and only the first claim goes ahead.
# == Schema Information
#
# Table name: once_keys
#
#  id         :bigint           not null, primary key
#  key        :text             not null
#  created_at :datetime         not null
#
class OnceKey < ApplicationRecord
  # True for the first claim of `key`, false for every one after. The unique
  # index decides, so two claims racing in separate processes can't both win.
  def self.claim(key)
    result = insert_all([{ key: key.to_s, created_at: Time.current }], unique_by: :key, returning: [:id])
    result.rows.any?
  end

  def self.claimed?(key)
    exists?(key: key.to_s)
  end
end
