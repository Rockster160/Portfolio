module Undo
  # Which interaction "undo" means.
  #
  # Only direct ones (a person said or pressed something), only ones that
  # changed something, never one already undone, never the one asking (or
  # anything it sits inside), and nothing older than effects are kept for.
  #
  # A filter matches the label's words first ("shower" finds "log Shower"),
  # then what the effects touched ("the fan" finds a HASS fan, "event" finds
  # an interaction that logged one). The newest match wins.
  module Finder
    module_function

    # How far back an undo with no words reaches when Buddy is asked. "Undo
    # that" means the thing just done; past this, the honest answer is
    # "nothing recent", not an offer to unpick their morning.
    UNASKED_WINDOW = 2.hours

    # How many recent candidates a filter is checked against. A filter is a
    # way of reaching past the last few things, not a search of the week.
    FILTER_DEPTH = 50

    FILLER = %w[the a an my that this last it please].freeze

    # Words that name a kind of thing rather than one thing, and the models
    # each one means.
    KINDS = {
      "event"    => ["ActionEvent"],
      "log"      => ["ActionEvent"],
      "list"     => ["ListItem"],
      "item"     => ["ListItem"],
      "chore"    => ["ChoreCompletion"],
      "prompt"   => ["Prompt"],
      "check-in" => ["Prompt"],
      "question" => ["Prompt"],
      "schedule" => ["ScheduledTrigger"],
      "reminder" => ["ScheduledTrigger"],
      "agenda"   => ["AgendaItem"],
      "calendar" => ["AgendaItem"],
      "timer"    => ["Timer"],
      "memory"   => ["BuddyMemory"],
      "link"     => ["User"],
      "car"      => ["tesla"],
      "tesla"    => ["tesla"],
      "nav"      => ["navigation"],
    }.freeze

    # `within` narrows the window for a caller that should only ever reach
    # back a little without being told what to look for.
    def newest(user, filter=nil, within: nil)
      scope = candidates(user)
      scope = scope.where(created_at: within.ago..) if within
      return scope.first if filter.blank?

      words = words_of(filter)
      return scope.first if words.empty?

      scope = scope.limit(FILTER_DEPTH).includes(:effects)
      scope.find { |interaction| matches?(interaction, words) }
    end

    # The undo currently holding a direct interaction undone. A redo is an
    # undo too, but it reverted an undo rather than something a person did,
    # so it is never what "redo" means.
    def newest_undo(user)
      held = Interaction.direct.where(user: user).where.not(undone_at: nil).where.not(undo_id: nil)
      scope = Interaction.undo.not_undone.undoable_window.where(id: held.select(:undo_id))
      scope.recent.first
    end

    def candidates(user)
      scope = Interaction.direct.not_undone.undoable_window.where(user: user)
      scope = scope.where(id: InteractionEffect.select(:interaction_id))
      excluded = asking_chain
      scope = scope.where.not(id: excluded) if excluded.any?
      scope.recent
    end

    # The interaction asking for the undo and every one it sits inside. A
    # `tell:undo` task runs inside the words that said "undo", and those words
    # must never be what gets undone.
    def asking_chain
      ids = []
      interaction = Interaction.current
      while interaction && ids.length < 20
        ids << interaction.id if interaction.persisted?
        interaction = interaction.parent || interaction.pending_parent
      end
      ids
    end

    def words_of(text)
      text.downcase.scan(/[\w'-]+/) - FILLER
    end

    def matches?(interaction, words)
      label_words = words_of(interaction.label.to_s)
      return true if (words - label_words).empty?

      effect_words = interaction.effects.flat_map { |effect| words_of(effect.label.to_s) }
      return true if (words - effect_words).empty?

      types = interaction.effects.map(&:target_type)
      words.all? { |word| Array(KINDS[word.singularize]).intersect?(types) }
    end
  end
end
