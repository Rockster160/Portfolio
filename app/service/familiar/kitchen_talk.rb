module Familiar
  # The household's kitchen tablet as the kitchen talents reach it: the board
  # of whoever's kitchen page there is, the asker's own first.
  module KitchenTalk
    module_function

    def board(user)
      pages = KitchenSend.kitchens_for(user).order(:id).to_a
      page = pages.find { |each_page| each_page.user_id == user.id } || pages.first
      raise ArgumentError, "there's no kitchen tablet set up" if page.nil?

      KitchenBoard.new(page.user)
    end

    def quick_timer(board, said)
      named(board.quick_timers, :label, said, "quick timer")
    end

    def button(board, said)
      named(board.buttons, :name, said, "button")
    end

    # The one whose name is what they said, else the one containing it.
    def named(items, key, said, kind)
      wanted = said.to_s.squish.downcase
      found = items.select { |item| item[key].to_s.downcase == wanted }
      found = items.select { |item| item[key].to_s.downcase.include?(wanted) } if found.empty?
      quoted = said.to_s.squish.inspect
      raise ArgumentError, "no #{kind} on the kitchen is called #{quoted}" if found.empty?
      raise ArgumentError, "#{quoted} could be #{found.pluck(key).to_sentence}" if found.many?

      found.first
    end
  end
end
