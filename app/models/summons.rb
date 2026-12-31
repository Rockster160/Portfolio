# == Schema Information
#
# Table name: summonses
#
#  id          :bigint           not null, primary key
#  answer_type :integer
#  options     :jsonb
#  params      :jsonb
#  question    :text
#  response    :jsonb
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  user_id     :bigint
#
class Summons < ApplicationRecord
  include Dispellable

  dispellable label: ->(summons) { "#{summons.question.to_s.truncate(40)} check-in" }

  belongs_to :user, inverse_of: :summonses

  # Deleting a summons is an ending like answering or skipping it, and the only
  # one that invokes nothing — so the form the familiar posted has to be closed
  # from here rather than from Familiar::SummonsDelivery.dispatch.
  after_destroy_commit :settle_familiar_forms
  # The count only moves correctly if every ending broadcasts, not just the
  # arrival — answering and deleting both take one off the dashboard title.
  after_commit :broadcast_pending_count
  # A spell filling a question in after the form was posted - a guess that takes
  # a while, a duration still running - reaches the form already on screen.
  after_update_commit :push_to_familiar_forms, if: -> {
    response.nil? && (saved_change_to_options? || saved_change_to_question?)
  }

  # An Energy or Capacity question on any check-in sets today's energy.
  after_update_commit -> { ::Energy.from_summons!(self) }, if: -> {
    saved_change_to_response? && response.present?
  }

  scope :unanswered, -> { where(response: nil) }

  enum :answer_type, {
    single: 0,
    many:   1,
  }

  def serialize(opts={})
    super.merge(
      url: persisted? ? Rails.application.routes.url_helpers.summons_url(self) : nil,
    )
  end

  private

  # Gone is as much an ending as answered: the next one in its queue is asked,
  # and a briefing it was holding goes out.
  def settle_familiar_forms
    ::Familiar::SummonsDelivery.discard!(user, id)
    ::Familiar::SummonsQueue.advance!(user, ::Familiar::SummonsQueue.name_of(self))
    ::Familiar::BriefingHold.release!(user)
  end

  def push_to_familiar_forms
    ::Familiar::FormAction.push_summons!(self)
  end

  def broadcast_pending_count
    ::IncantationChannel.broadcast({ summons_count: user.summonses.unanswered.count }, user)
  end
end
