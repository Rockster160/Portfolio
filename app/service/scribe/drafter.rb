module Scribe
  # One stretch of drafting: hands the session a message and answers its tool
  # calls until it replies. The session ends with a proposal (posted by
  # `propose` itself) or a question; `run!` returns its last words either way.
  #
  # The tools only ever read, apart from `propose`, which only posts a card.
  # Nothing reaches a spell until the person approves it (Scribe.approve!).
  class Drafter
    MODEL  = ENV.fetch("SCRIBE_MODEL", "claude-opus-5-5")
    EFFORT = "medium".freeze
    # Reading a few spells, checking and fixing a draft takes a dozen or so.
    MAX_ROUNDS = 40
    FIND_LIMIT = 40

    PRIMER = Rails.root.join("app/service/scribe/primer.md")
    DOCS = {
      "attunements" => "docs/arcana_attunement_syntax.md",
      "named_args"  => "docs/arcana_named_args_reference.md",
      "anchors"     => "docs/arcana_anchors.md",
    }.freeze

    FIELD_PROPS = {
      name:             { type: :string, description: "The spell's name" },
      description:      { type: :string, description: "A line on what it does, for the spell list" },
      attunement:       { type: :string, description: "What makes it run; empty for a prophecy-only spell" },
      prophecy:         { type: :string, description: "When it runs on the clock; empty for none" },
      code:             { type: :string, description: "The whole of the spell's code, not a fragment" },
      enabled:          { type: :boolean, description: "Whether it runs at all" },
      familiar_enabled: { type: :boolean, description: "Whether Familiar can run it when asked" },
    }.freeze

    TOOLS = [
      {
        name:        :find_spells,
        description: "Their spells whose name, attunement or code contains `query` (all of them when " \
                     "it's empty): id, name, attunement, prophecy, whether it's enabled. Read the code " \
                     "with read_spell.",
        parameters:  {
          type:       :object,
          properties: { query: { type: :string, description: "Words to look for; empty for all" } },
        },
      },
      {
        name:        :read_spell,
        description: "One of their spells in full: name, description, attunement, prophecy, enabled " \
                     "and code.",
        parameters:  {
          type:       :object,
          properties: { id: { type: :integer } },
          required:   [:id],
        },
      },
      {
        name:        :arcana_docs,
        description: "Reference pages: `attunements` (the full attunement syntax), `named_args` (named " \
                     "arguments to sigil spells), `anchors` (prophecy times relative to sunset, " \
                     "events and the like).",
        parameters:  {
          type:       :object,
          properties: { topic: { type: :string, enum: DOCS.keys } },
          required:   [:topic],
        },
      },
      {
        name:        :check,
        description: "Checks code, an attunement and a prophecy the way `propose` will, without " \
                     "proposing anything. Returns every problem found.",
        parameters:  {
          type:       :object,
          properties: FIELD_PROPS.slice(:code, :attunement, :prophecy),
          required:   [:code],
        },
      },
      {
        name:        :propose,
        description: "Puts one spell's change in front of them to approve, as a card with the diff. " \
                     "Call it once per spell when the brief touches several. For an update send " \
                     "only the columns that change. Checked first; comes back with the problems " \
                     "instead when there are any, and with the change's draft_id when it's posted.",
        parameters:  {
          type:       :object,
          properties: {
            action:   { type: :string, enum: %w[create update delete] },
            spell_id: { type: :integer, description: "The spell to update or delete" },
            draft_id: {
              type:        :integer,
              description: "To revise a change you already proposed, its draft_id. A change to the " \
                           "same spell, or a new spell under the same name, finds its own without it.",
            },
            summary:  {
              type:        :string,
              description: "Two or three plain sentences for them: what the change does and " \
                           "anything they should know. No code.",
            },
            **FIELD_PROPS,
          },
          required:   %i[action summary],
        },
      },
    ].freeze

    def self.run!(draft, message)
      new(draft).run!(message)
    end

    def initialize(draft, session: nil)
      @draft   = draft
      @user    = draft.user
      @session = session || Session.new(draft.session_id)
    end

    def run!(message)
      resumed = @session.open!(system: prompt, model: MODEL, effort: EFFORT, tools: TOOLS)[:resumed] == true
      answer  = @session.say(resumed ? message : [recap, message].compact.join("\n\n"))
      rounds  = 0
      while answer[:kind].to_s == "calls"
        raise Session::Failed, "still going after #{MAX_ROUNDS} rounds" if (rounds += 1) > MAX_ROUNDS

        results = Array(answer[:calls]).map { |call| { id: call[:id], output: output(call) } }
        answer  = @session.answer(results)
      end
      answer[:text].to_s.strip
    ensure
      @session.close
    end

    def prompt
      [PRIMER.read, Spell.schema(@user, source: @draft.session_schema).to_s].join("\n\n")
    end

    # What a session started over needs to know about the draft so far, when
    # the one that worked on it is gone.
    def recap
      return nil if @draft.proposed_at.nil? && @draft.question.blank?

      lines = ["You worked on this before, in a session that's gone now. Where it got to:"]
      lines << "The brief:\n#{@draft.request}"
      lines << "You asked them: #{@draft.question}" if @draft.question.present?
      if @draft.proposed_at
        lines << "You proposed (#{@draft.action} spell #{@draft.spell_id.inspect}): #{@draft.summary}"
        lines << "It is #{@draft.status} now."
        lines << "The columns you proposed:\n#{JSON.pretty_generate(@draft.proposal)}"
      end
      lines.join("\n\n")
    end

    def output(call)
      args = call[:arguments].is_a?(Hash) ? call[:arguments].deep_stringify_keys : {}
      result = (
        case call[:name].to_s
        when "find_spells" then find_spells(args["query"])
        when "read_spell"  then read_spell(args["id"])
        when "arcana_docs" then arcana_docs(args["topic"])
        when "check"      then check(args)
        when "propose"    then Scribe.propose!(@draft, args)
        else { error: "there's no tool called #{call[:name]}" }
        end
      )
      result.is_a?(String) ? result : JSON.generate(result)
    rescue StandardError => e
      Rails.logger.warn("[Scribe::Drafter] #{call[:name]} failed: #{e.class}: #{e.message}")
      JSON.generate(error: "#{e.class}: #{e.message}")
    end

    def spells
      @user.spells.where(archived_at: nil)
    end

    def find_spells(query)
      scope = spells.order(:tree_order, :id)
      if query.present?
        like  = "%#{Spell.sanitize_sql_like(query.to_s)}%"
        scope = scope.where("name ILIKE :q OR attunement ILIKE :q OR code ILIKE :q", q: like)
      end
      found = scope.limit(FIND_LIMIT).map { |spell|
        { id: spell.id, name: spell.name, attunement: spell.attunement, prophecy: spell.prophecy, enabled: spell.enabled }
      }
      { spells: found, more: scope.count > FIND_LIMIT }
    end

    def read_spell(id)
      spell = spells.find_by(id: id)
      return { error: "no active spell of theirs has id #{id.inspect}" } if spell.nil?

      Scribe.snapshot(spell).merge("id" => spell.id, "sigil" => spell.sigil?)
    end

    def arcana_docs(topic)
      path = DOCS[topic.to_s]
      path ? Rails.root.join(path).read : { error: "topics: #{DOCS.keys.join(", ")}" }
    end

    def check(args)
      found = Scribe.check(@draft, args.slice("code", "attunement", "prophecy"))
      found.merge(ok: found[:errors].empty?)
    end
  end
end
