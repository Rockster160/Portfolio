module Familiar
  # Forms a spell opened while it ran. A spell like "Add Filament" does nothing
  # but open a summons and says nothing back, so without the ids the turn ends
  # at "it was invoked" and the person is left to fill in a blank form. With
  # them the turn can open the form and fill it from what they already said.
  module OpenedSummonses
    module_function

    HOW = "It opened a form for them (%<forms>s). Don't stop at that: open it with " \
          "`read_summons` and that id, fill every field you can from what they told you or " \
          "showed you, and send it with `answer_summons`, so it reaches them already filled " \
          "in.".freeze

    def add(result, ctx, since:)
      opened = opened_since(ctx.user, since)
      return result if opened.empty? || !result.is_a?(Hash)

      listed = opened.map { |summons| "summons #{summons[:id]}, \"#{summons[:title]}\"" }.join("; ")
      # A spell that said nothing came with "say it's done", which is exactly
      # the wrong ending when what it did was hand them a blank form.
      said = result[:how] if result[:answer].present?
      result.merge(summonses: opened, how: [format(HOW, forms: listed), said].compact.join(" "))
    end

    def opened_since(user, since)
      return [] unless user.respond_to?(:summonses)

      opened = user.summonses.unanswered.where(created_at: since..).order(:id)
      opened.map { |summons| { id: summons.id, title: summons.question } }
    end
  end
end
