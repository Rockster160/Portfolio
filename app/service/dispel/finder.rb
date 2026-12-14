module Dispel
  # Which interaction a dispel means.
  #
  # Only direct ones (a person said or pressed something), only ones that
  # changed something, never one already dispelled, never the one asking (or
  # anything it sits inside), and nothing older than effects are kept for.
  #
  # A filter matches the label's words first ("shower" finds "log Shower"),
  # then what the effects touched ("the fan" finds a HASS fan, "event" finds
  # an interaction that logged one). The newest label match wins, and only
  # with none does the newest match through its effects.
  module Finder
    module_function

    # How far back a dispel with no words reaches when the familiar is asked. "Undo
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
      "prompt"   => ["Summons"],
      "summons"  => ["Summons"],
      "check-in" => ["Summons"],
      "question" => ["Summons"],
      "schedule" => ["Vow"],
      "reminder" => ["Vow"],
      "vow"      => ["Vow"],
      "agenda"   => ["AgendaItem"],
      "calendar" => ["AgendaItem"],
      "timer"    => ["Timer"],
      "memory"   => ["Lore"],
      "lore"     => ["Lore"],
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

      # A thing named for the words beats a newer one that only touched
      # something with that name on the way: "quiet" is the quiet press, not a
      # later answer that happened to move the quiet timer.
      recent = scope.limit(FILTER_DEPTH).includes(:effects).to_a
      recent.find { |interaction| label_matches?(interaction, words) } ||
        recent.find { |interaction| matches?(interaction, words) }
    end

    # The dispel currently holding a direct interaction dispelled. A recast is a
    # dispel too, but it reverted a dispel rather than something a person did,
    # so it is never what "recast" means.
    def newest_dispel(user)
      held = Interaction.direct.where(user: user).where.not(dispelled_at: nil)
      held = held.where.not(dispel_id: nil)
      scope = Interaction.dispel.not_dispelled.dispellable_window.where(id: held.select(:dispel_id))
      scope.recent.first
    end

    def candidates(user)
      scope = Interaction.direct.not_dispelled.dispellable_window.where(user: user)
      scope = scope.where(id: InteractionEffect.select(:interaction_id))
      excluded = asking_chain
      scope = scope.where.not(id: excluded) if excluded.any?
      scope.recent
    end

    # The interaction asking for the dispel and every one it sits inside. A
    # `incant:undo` spell runs inside the words that said "undo", and those words
    # must never be what gets dispelled.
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

    def label_matches?(interaction, words)
      (words - words_of(interaction.label.to_s)).empty?
    end

    def matches?(interaction, words)
      return true if label_matches?(interaction, words)

      effect_words = interaction.effects.flat_map { |effect| words_of(effect.label.to_s) }
      return true if (words - effect_words).empty?

      types = interaction.effects.map(&:target_type)
      words.all? { |word| Array(KINDS[word.singularize]).intersect?(types) }
    end
  end
end
