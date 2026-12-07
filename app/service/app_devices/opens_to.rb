module AppDevices
  # Where a device opens: Buddy's own chat, another chat, or a board. Kept on
  # the device as `chat:<id>` or `board:<id>`; blank is Buddy, which is also
  # what a chat or board that's gone falls back to.
  module OpensTo
    module_function

    PATTERN = /\A(chat|board):(\d+)\z/

    # Grouped for the device page's picker: label => [[value, name], ...].
    def choices(user)
      chats = user.byte_conversations.active.real.not_board.not_kiosk.ordered
      boards = ::ByteConversation.accessible_boards_for(user).ordered
      {
        "Buddy"  => [["", "Buddy"]],
        "Chats"  => chats.map { |chat| ["chat:#{chat.id}", chat.display_name] },
        "Boards" => boards.map { |board| ["board:#{board.id}", board.display_name] },
      }.compact_blank
    end

    # Only a chat or board this person can open is kept.
    def cast(user, value)
      conversation(user, value) ? value.to_s : ""
    end

    # The pet the app's icon wears: the one in the chat or board it opens to,
    # otherwise the person's own Buddy. A chat with no pet in it is Buddy's.
    def pet(user, value)
      opened = conversation(user, value)
      opened = nil unless opened&.buddy?
      opened ||= ::ByteConversation.primary_for(user)
      theme = opened&.buddy_theme || ::ByteConversation.default_theme_for(user)
      Buddy::Companion.find(theme).theme
    end

    def conversation(user, value)
      kind, id = value.to_s.match(PATTERN)&.captures
      return if kind.nil?

      scope = (
        if kind == "board"
          ::ByteConversation.accessible_boards_for(user)
        else
          user.byte_conversations.active.not_board
        end
      )
      scope.find_by(id: id)
    end
  end
end
