# Arcana's way onto a quest board, so something done elsewhere can tick off the
# quest that stands for it.
class Arcana::Runes::QuestBoard < Arcana::Runes::Base
  def transmute(value)
    case value
    when ::QuestBoard then value
    else board_named(value)
    end
  end

  # QuestBoard.mark_done("Animal Crossing", "Turnip Prices AM", event) -> true
  # when it ticked the quest off for today, false when it was already done or
  # there's no such board or quest.
  def mark_done(board, quest, event=nil)
    board = transmute(board)
    return false if board.nil?

    event = @casting.transmute(event, :ActionEvent) if event.present?
    board.mark_done!(quest, event: event.is_a?(::ActionEvent) ? event : nil).present?
  end

  private

  def board_named(name)
    @casting.user.quest_boards.find_by("LOWER(name) = ?", name.to_s.squish.downcase)
  end
end
