module Familiar
  # The talents Familiar is offered, in two stages.
  #
  # Every talent used to ship its full schema on every model call -
  # eighty-odd descriptions, ~200KB of JSON, most of the input tokens of a turn
  # that only wanted to say hello. A long description is not the same thing as
  # a findable one, either: the edge probes keep catching the right talent lost
  # in the pile.
  #
  # So a turn starts with the FRAME (the read talents and silent side effects the
  # Turn answers itself), the talents marked `always:`, and every other
  # talent under its own name with only its one-line `summary` and no arguments.
  # The model picks from that list the way it picks any tool - by name - and
  # calling one OPENS it: nothing runs, its full schema takes the summary's
  # place for the rest of the turn, and the model makes the real call next.
  #
  # Each summary is an entry of its own rather than part of one loading
  # function's description. The model reads a tool list by its names, and one
  # vague "load" function beside `get_context` loses to `get_context`.
  #
  # Nothing here knows any talent by name. Which side of the line a talent sits on
  # is the `always:` it registered with, and what its entry says is its own
  # `summary:`.
  module TalentIndex
    module_function

    # A round spent only opening talents doesn't count toward Turn::MAX_ROUNDS -
    # it bought nothing the person can see. Capped, so a model that keeps
    # opening more can't spend the turn reading manuals.
    MAX_LOAD_ROUNDS = 2

    # Everything a turn can be offered, in full - the shape before the index,
    # and still the shape a seed that names its talents gets (see
    # Turn#seed_talents), since those are already narrowed to a handful.
    def everything(user:, conversation: nil)
      [*frame(user), *Familiar::Talents.function_schemas(user: user, conversation: conversation)]
    end

    # The first stage, with whatever has been opened since in full. Each talent
    # keeps its place in the list whether it's a summary or a schema, so the
    # list only changes from the first one opened onward.
    def schemas(user:, loaded: [], conversation: nil)
      wanted = loaded.to_set(&:to_sym)
      [
        *frame(user),
        *Familiar::Talents.offered(user: user, conversation: conversation).map { |talent|
          next Familiar::Talents.function_schema(talent, user: user) if Familiar::Talents.always?(talent)
          next Familiar::Talents.function_schema(talent, user: user) if wanted.include?(talent[:name])

          entry(talent, user: user)
        },
      ]
    end

    # The talents the Turn answers itself. Small, and needed on turns that never
    # act at all, so they're never behind the index.
    def frame(user)
      [
        Familiar::Oracle::ContextTalent.schema(user: user, briefing: false),
        Familiar::Oracle::SummonsTalent.schema,
        Familiar::Oracle::ImageTalent.schema,
        Familiar::Oracle::AttunementTalent.schema,
        *Familiar::SideEffects.function_schemas,
      ]
    end

    def indexed(user:, conversation: nil)
      Familiar::Talents.offered(user: user, conversation: conversation).reject { |talent| Familiar::Talents.always?(talent) }
    end

    # A talent before it's opened: its name and when to reach for it. No
    # arguments, so a call can only ever mean "this one" and never runs.
    def entry(talent, user: nil)
      {
        type:        :function,
        name:        talent[:name],
        description: [talent[:summary].to_s, Familiar::Talents.roster_line(talent, user)].compact.join(" "),
        strict:      true,
        parameters:  { type: :object, properties: {}, required: [], additionalProperties: false },
      }
    end

    # Whether this call is a talent being picked rather than used: one on the
    # index, not opened yet this turn, and called with nothing - which is all
    # its entry lets it carry. A call that does arrive with arguments is the
    # talent being used, and runs.
    def opening?(name, args, loaded:)
      talent = Familiar::Talents[name]
      return false if talent.nil? || Familiar::Talents.always?(talent) || loaded.include?(talent[:name])

      args.blank? || (args.respond_to?(:values) && args.values.all?(&:blank?))
    end

    # Opens it for the rest of the turn (`loaded` is a Set the caller keeps)
    # and says so. "Nothing has happened" is the half that matters: the model
    # called the thing it wanted, and must not tell them it's done.
    def open(name, loaded:)
      loaded << name.to_s.to_sym
      {
        opened: name.to_s,
        how:    "Nothing has happened yet - this only opened it. Its full instructions and arguments " \
                "are in your tool list now: read them and call #{name} again with its arguments, on " \
                "this round. Don't tell them you're looking.",
      }
    end
  end
end
