# == Schema Information
#
# Table name: agenda_invitations
#
#  id             :bigint           not null, primary key
#  responded_at   :datetime
#  status         :integer          default("needs_action"), not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  agenda_item_id :bigint           not null
#  invited_by_id  :bigint
#  user_id        :bigint           not null
#

# Someone asked to an event, and their answer.
#
# Unlike AgendaGuest, which is a contact kept on a list for reference, this is
# a person with an account: they are told about it, the event shows as waiting
# on them until they answer, and the others on it hear the answer. They needn't
# be on the calendar the event is on. Someone who isn't sees the event, the
# calendar's name and their own drive (AgendaItem#guest_viewer?).
class AgendaInvitation < ApplicationRecord
  include Dispellable

  dispellable label: ->(invitation) { "#{invitation.user&.username} asked to #{invitation.agenda_item&.name}" }

  enum :status, { needs_action: 0, accepted: 1, tentative: 2, declined: 3 }, default: :needs_action

  # The same words Google uses for an attendee's answer, which is what the
  # calendar page already draws and the RSVP buttons already send.
  RESPONSE_STATUSES = {
    needs_action: "needsAction",
    accepted:     "accepted",
    tentative:    "tentative",
    declined:     "declined",
  }.freeze

  # Each answer as its button says it.
  ANSWER_LABELS = {
    accepted:  "Going",
    tentative: "Maybe",
    declined:  "Can't go",
  }.freeze

  # Each attendee's answer as it reads beside their name, keyed by the
  # response status the calendar page carries, no answer included.
  STATUS_LABELS = RESPONSE_STATUSES.to_h { |status, response|
    [response, ANSWER_LABELS.fetch(status, "No answer yet")]
  }.freeze

  # What each answer reads as, to everyone else on it.
  ANSWER_WORDS = {
    accepted:  "is going to",
    tentative: "might make it to",
    declined:  "can't make it to",
  }.freeze

  belongs_to :agenda_item, inverse_of: :invitations
  belongs_to :user
  belongs_to :invited_by, class_name: "User", optional: true

  validates :user_id, uniqueness: { scope: :agenda_item_id }

  after_commit :refresh_item
  after_commit :refresh_travel, on: [:create, :destroy]

  def self.status_for(response)
    RESPONSE_STATUSES.key(response.to_s)
  end

  def response_status = RESPONSE_STATUSES.fetch(status.to_sym)

  def display_name(viewer=nil) = PersonNames.for(user, viewer: viewer)

  # Answers it, and tells the others on it. The same answer twice tells nobody.
  def respond!(response)
    status = self.class.status_for(response)
    raise ArgumentError, "Unknown response: #{response}" if status.nil?
    return false if status.to_s == self.status

    update!(status: status, responded_at: Time.current)
    AgendaInvitationNotifyWorker.perform_async(id, :answered.to_s)
    true
  end

  def serialize(viewer=nil)
    {
      id:              id,
      user_id:         user_id,
      display_name:    display_name(viewer),
      response_status: response_status,
      self:            viewer.present? && viewer.id == user_id,
    }
  end

  private

  def refresh_travel
    item = AgendaItem.find_by(id: agenda_item_id)
    item.refresh_travel if item&.agenda
  end

  # The calendar page reads items through `updated_at` (AgendaSyncController#
  # delta), so the item's stamp moves for the answer to reach every open page.
  # A column write, for the same reason as AgendaGuest#refresh_item.
  def refresh_item
    item = agenda_item
    return if item.nil? || item.destroyed? || !AgendaItem.exists?(id: item.id)

    item.update_columns(updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
    item.broadcast!
  end
end
