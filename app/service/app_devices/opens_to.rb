module AppDevices
  # Where a device opens: the familiar's own chat, another chat, or a hearth. Kept
  # on the device as `chat:<id>` or `hearth:<id>`; blank is the familiar's, which is
  # also what a chat or hearth that's gone falls back to.
  module OpensTo
    module_function

    PATTERN = /\A(chat|hearth):(\d+)\z/

    # Grouped for the device page's picker: label => [[value, name], ...].
    def choices(user)
      chats = user.conversations.active.real.not_hearth.not_kiosk.ordered
      hearths = ::Conversation.accessible_hearths_for(user).ordered
      {
        "Familiar" => [["", "Familiar"]],
        "Chats"    => chats.map { |chat| ["chat:#{chat.id}", chat.display_name] },
        "Hearths"  => hearths.map { |hearth| ["hearth:#{hearth.id}", hearth.display_name] },
      }.compact_blank
    end

    # Only a chat or hearth this person can open is kept.
    def cast(user, value)
      conversation(user, value) ? value.to_s : ""
    end

    # The pet the app's icon wears: the one in the chat or hearth it opens to,
    # otherwise the person's own familiar. A chat with no pet in it is the familiar's.
    def pet(user, value)
      opened = conversation(user, value)
      opened = nil unless opened&.familiar?
      opened ||= ::Conversation.primary_for(user)
      theme = opened&.familiar_theme || ::Conversation.default_theme_for(user)
      Familiar::Companion.find(theme).theme
    end

    def conversation(user, value)
      kind, id = value.to_s.match(PATTERN)&.captures
      return if kind.nil?

      scope = (
        if kind == "chat"
          user.conversations.active.not_hearth
        else
          ::Conversation.accessible_hearths_for(user)
        end
      )
      scope.find_by(id: id)
    end
  end
end
