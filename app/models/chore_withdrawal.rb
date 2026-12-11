# == Schema Information
#
# Table name: chore_withdrawals
#
#  id             :bigint           not null, primary key
#  amount_pebbles :integer          not null
#  note           :text
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  user_id        :bigint           not null
#
class ChoreWithdrawal < ApplicationRecord
  include Castable

  belongs_to :user

  # Invoke Arcana on each lifecycle change so spells can react
  # to withdrawals (e.g. log to a journal, send an SMS, snapshot a
  # balance). Pattern mirrors ChoreCompletion's `:chore_completion`
  # invocation; here the scope is `:chore_withdrawal`.
  after_create_commit  :invoke_created
  after_update_commit  :invoke_updated
  after_destroy_commit :invoke_destroyed

  # History search via the app-wide `.query(q)` scope.
  #   notes:test / note:test → note ILIKE %test%
  #   time>2026-05-01        → created_at > date
  #   bare keyword           → matches across note
  search_terms :id, :note, :amount_pebbles,
    notes:  :note,
    amount: :amount_pebbles,
    time:   :created_at

  validates :amount_pebbles, numericality: { greater_than: 0 }

  def arcana_attrs(action:)
    {
      id:             id,
      action:         action,
      amount_pebbles: amount_pebbles,
      note:           note.to_s,
      created_at:     created_at&.iso8601(3),
    }
  end

  private

  def invoke_created
    ::Arcana.invoke(user, :chore_withdrawal, with_arcana_attrs(arcana_attrs(action: :created)))
  end

  def invoke_updated
    ::Arcana.invoke(user, :chore_withdrawal, with_arcana_attrs(arcana_attrs(action: :updated)))
  end

  def invoke_destroyed
    ::Arcana.invoke(user, :chore_withdrawal, with_arcana_attrs(arcana_attrs(action: :destroyed)))
  end
end
