module Archetypes
  # The spells attuned to one `enchantment` invocation of an instance. A spell
  # counts when its attunement is on the `enchantment` scope, names the
  # instance or its archetype, and holds the invocation's own term
  # (`on::napping`). Read from the attunement's terms rather than matched
  # against a payload, so a spell that also asks about another enchantment
  # (`place::home`) still shows.
  class Attunements
    SCOPE = ::Enchantments::INVOKE_SCOPE.to_s

    def initialize(user, archetype)
      @archetype = archetype
      @spells = user.spells.active.where("attunement ILIKE ?", "#{SCOPE}%").order(:name).to_a
    end

    # `instance` is the instance the attunement is written for, or the
    # archetype's name when it has none.
    def attunement(instance, kind, name)
      "#{SCOPE}::#{instance} #{kind}::#{name}"
    end

    def spells_for(instance, kind, name)
      names = [instance.to_s.downcase, @archetype.name.downcase]
      @spells.select { |spell|
        terms = ::Arcana::AttunementMatch.terms(spell.attunement)
        next false unless ::Arcana::AttunementMatch.scope_of(spell.attunement) == SCOPE

        names_target = terms.any? { |term| term_value(term)&.downcase.in?(names) }
        names_target && terms.any? { |term| invocation_term?(term, kind, name) }
      }
    end

    private

    def term_value(term)
      term.to_s.split(/::?/, 2).last&.delete('"')
    end

    def invocation_term?(term, kind, name)
      term.to_s.match?(/\A#{Regexp.escape(kind.to_s)}::?"?#{Regexp.escape(name.to_s)}"?\z/i)
    end
  end
end
