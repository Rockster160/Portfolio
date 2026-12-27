# What a person is called, to whoever is looking.
#
# The nickname the viewer gave their contact comes first, then the name the
# person picked for themselves on their account, then the name the viewer keeps
# their contact under, then their username or email.
class PersonNames < ActiveSupport::CurrentAttributes
  # Each viewer's own names for the people their contacts are linked to, read
  # once a request.
  attribute :books

  class << self
    def for(user, viewer: nil)
      return "Someone" if user.nil?

      given = viewer.present? && viewer.id != user.id ? book(viewer)[user.id] : nil
      name = given&.dig(:nickname) || user.nickname.presence || given&.dig(:name)
      name || user.username.presence || user.email.presence || "Someone"
    end

    # Contacts and nicknames saved partway through a request are read again.
    def forget!
      self.books = nil
    end

    private

    def book(viewer)
      self.books ||= {}
      books[viewer.id] ||= viewer.contacts.where.not(friend_id: nil).order(id: :desc).to_h { |contact|
        [contact.friend_id, { nickname: nickname_of(contact), name: name_of(contact) }]
      }
    end

    # A contact's nicknames are a comma-separated list, the first being the main one. They match
    # in any case, so one typed all in lowercase is shown capitalized.
    def nickname_of(contact)
      nickname = contact.nickname.to_s.split(",").first.to_s.strip.presence
      return nickname if nickname.nil? || nickname != nickname.downcase

      nickname.split.map(&:upcase_first).join(" ")
    end

    # A contact saved under the username or email it was added by names nobody.
    def name_of(contact)
      name = contact.name.to_s.strip.presence
      return if name.nil? || name.include?("@")

      name.casecmp?(contact.friend&.username.to_s) ? nil : name
    end
  end
end
