module Familiar
  # "Venmo mom 30" names a spell the companion can run. A message that names
  # one is a request for that spell, so it isn't filed as something missing
  # until the spell has been tried in the same turn.
  module NamedSpell
    # Shorter names ("Fan", "TV") turn up inside ordinary sentences too often
    # to be read as a request for the spell.
    SHORTEST = 4

    def self.check!(ctx)
      return if ctx.called?(:cast_spell)

      name = named_in(ctx.user, ctx.said)
      return if name.nil?

      # A refusal reaches the model cut to 200 characters (Turn.resolve_failure).
      raise "Not filed: \"#{name.first(60)}\" is one of their spells. Run it with cast_spell, " \
            "and file only if it can't do what they asked."
    end

    # The longest name wins, so "Printer - Preheat" is named over "Printer".
    def self.named_in(user, said)
      return nil if said.blank?

      names = Familiar::Talents.sigil_names(user) + Familiar::Talents.attuned_spell_names(user)
      names = names.map { |name| name.to_s.strip }.select { |name| name.length >= SHORTEST }
      names.sort_by { |name| -name.length }.find { |name|
        said.match?(/(?<![[:alnum:]])#{Regexp.escape(name)}(?![[:alnum:]])/i)
      }
    end
  end
end
