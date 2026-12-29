# Someone on an event's guest list, and where that person stands: one of their contacts, or only
# the name that was typed.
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
#  name           :text
#  status         :integer          default("invited"), not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  agenda_item_id :bigint           not null
#  contact_id     :bigint
#

class AgendaGuest < ApplicationRecord
  include Dispellable

  dispellable label: ->(guest) { "#{guest.display_name} on #{guest.agenda_item&.name}" }

  enum :status, { invited: 0, confirmed: 1, tentative: 2, declined: 3 }, default: :invited

  belongs_to :agenda_item, inverse_of: :guests
  belongs_to :contact, optional: true

  validates :contact_id, uniqueness: { scope: :agenda_item_id }, allow_nil: true
  validates :name, presence: true, unless: :contact_id?
  validates :name, length: { maximum: 100 }

  after_commit :refresh_item

  # Who's coming first, then the maybes, the ones who haven't answered, and the
  # ones who said no, alphabetical inside each.
  LIST_ORDER = %w[confirmed tentative invited declined].freeze

  def self.in_list_order(guests)
    guests.sort_by { |guest| [LIST_ORDER.index(guest.status), guest.display_name.downcase] }
  end

  def display_name
    contact ? contact.full_name : name.to_s
  end

  # Turns a typed name into one of `user`'s contacts: the one already saved under that name, or a
  # new one. Someone who turns out to be on the list as that contact already keeps that one entry.
  def save_contact!(user)
    return contact if contact

    transaction {
      person = user.contacts.named(name).first
      first, last = name.squish.split(" ", 2)
      person ||= user.contacts.create!(name: first, last_name: last)
      if agenda_item.guests.exists?(contact: person)
        destroy!
      else
        update!(contact: person, name: nil)
      end
      person
    }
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
