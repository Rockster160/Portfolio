# One of their contacts on an event's guest list, and where that person stands.
#
# Kept for their own reference and nothing else: no row here is ever sent to
# Google, mailed, texted or pushed, so adding someone tells nobody. Google's own
# invite list for a synced event is a different thing, read from the event's
# metadata (AgendaItem#attendees).
# == Schema Information
#
# Table name: agenda_guests
#
#  id             :bigint           not null, primary key
#  status         :integer          default("invited"), not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  agenda_item_id :bigint           not null
#  contact_id     :bigint           not null
#
class AgendaGuest < ApplicationRecord
  include Dispellable

  dispellable label: ->(guest) { "#{guest.contact&.name} on #{guest.agenda_item&.name}" }

  enum :status, { invited: 0, confirmed: 1, tentative: 2, declined: 3 }, default: :invited

  belongs_to :agenda_item, inverse_of: :guests
  belongs_to :contact

  validates :contact_id, uniqueness: { scope: :agenda_item_id }

  after_commit :refresh_item

  # Who's coming first, then the maybes, the ones who haven't answered, and the
  # ones who said no, alphabetical inside each.
  LIST_ORDER = %w[confirmed tentative invited declined].freeze

  def self.in_list_order(guests)
    guests.sort_by { |guest| [LIST_ORDER.index(guest.status), guest.display_name.downcase] }
  end

  def display_name
    [contact&.name, contact&.last_name].compact_blank.join(" ")
  end

  def serialize
    { id: id, contact_id: contact_id, name: display_name, status: status }
  end

  private

  # The calendar page reads items through `updated_at` (AgendaSyncController#
  # delta), so the item's stamp moves for the list to reach an open page. A
  # column write rather than a touch, because a save of the item would run its
  # callbacks: Arcana invocations and the travel chain.
  def refresh_item
    item = AgendaItem.find_by(id: agenda_item_id)
    return if item.nil?

    item.update_columns(updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
    item.agenda.broadcast!
  end
end
