module JilDrafts
  # One stretch of drafting: hands the session a message and answers its tool
  # calls until it replies. The session ends with a proposal (posted by
  # `propose` itself) or a question; `run!` returns its last words either way.
  #
  # The tools only ever read, apart from `propose`, which only posts a card.
  # Nothing reaches a task until the person approves it (JilDrafts.approve!).
  class Drafter
    MODEL  = ENV.fetch("JIL_DRAFT_MODEL", "claude-opus-5-5")
    EFFORT = "medium".freeze
    # Reading a few tasks, checking and fixing a draft takes a dozen or so.
    MAX_ROUNDS = 40
    FIND_LIMIT = 40

    PRIMER = Rails.root.join("app/service/jil_drafts/primer.md")
    DOCS = {
      "listeners"  => "docs/jil_listener_syntax.md",
      "named_args" => "docs/jil_named_args_reference.md",
      "anchors"    => "docs/jil_anchors.md",
    }.freeze

    FIELD_PROPS = {
      name:        { type: :string, description: "The task's name" },
      description: { type: :string, description: "A line on what it does, for the task list" },
      listener:    { type: :string, description: "What makes it run; empty for a cron-only task" },
      cron:        { type: :string, description: "When it runs on the clock; empty for none" },
      code:        { type: :string, description: "The whole of the task's code, not a fragment" },
      enabled:     { type: :boolean, description: "Whether it runs at all" },
    }.freeze

    TOOLS = [
      {
        name:        :find_tasks,
        description: "Their tasks whose name, listener or code contains `query` (all of them when " \
                     "it's empty): id, name, listener, cron, whether it's enabled. Read the code " \
                     "with read_task.",
        parameters:  {
          type:       :object,
          properties: { query: { type: :string, description: "Words to look for; empty for all" } },
        },
      },
      {
        name:        :read_task,
        description: "One of their tasks in full: name, description, listener, cron, enabled and code.",
        parameters:  {
          type:       :object,
          properties: { id: { type: :integer } },
          required:   [:id],
        },
      },
      {
        name:        :jil_docs,
        description: "Reference pages: `listeners` (the full listener syntax), `named_args` (named " \
                     "arguments to function tasks), `anchors` (cron times relative to sunset, " \
                     "events and the like).",
        parameters:  {
          type:       :object,
          properties: { topic: { type: :string, enum: DOCS.keys } },
          required:   [:topic],
        },
      },
      {
        name:        :check,
        description: "Checks code, a listener and a cron the way `propose` will, without " \
                     "proposing anything. Returns every problem found.",
        parameters:  {
          type:       :object,
          properties: FIELD_PROPS.slice(:code, :listener, :cron),
          required:   [:code],
        },
      },
      {
        name:        :propose,
        description: "Puts one task's change in front of them to approve, as a card with the diff. " \
                     "Call it once per task when the brief touches several. For an update send " \
                     "only the columns that change. Checked first; comes back with the problems " \
                     "instead when there are any, and with the change's draft_id when it's posted.",
        parameters:  {
          type:       :object,
          properties: {
            action:   { type: :string, enum: %w[create update delete] },
            task_id:  { type: :integer, description: "The task to update or delete" },
            draft_id: {
              type:        :integer,
              description: "To revise a change you already proposed, its draft_id. A change to the " \
                           "same task, or a new task under the same name, finds its own without it.",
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
      [PRIMER.read, Task.schema(@user, source: @draft.session_schema).to_s].join("\n\n")
    end

    # What a session started over needs to know about the draft so far, when
    # the one that worked on it is gone.
    def recap
      return nil if @draft.proposed_at.nil? && @draft.question.blank?

      lines = ["You worked on this before, in a session that's gone now. Where it got to:"]
      lines << "The brief:\n#{@draft.request}"
      lines << "You asked them: #{@draft.question}" if @draft.question.present?
      if @draft.proposed_at
        lines << "You proposed (#{@draft.action} task #{@draft.task_id.inspect}): #{@draft.summary}"
        lines << "It is #{@draft.status} now."
        lines << "The columns you proposed:\n#{JSON.pretty_generate(@draft.proposal)}"
      end
      lines.join("\n\n")
    end

    def output(call)
      args = call[:arguments].is_a?(Hash) ? call[:arguments].deep_stringify_keys : {}
      result = (
        case call[:name].to_s
        when "find_tasks" then find_tasks(args["query"])
        when "read_task"  then read_task(args["id"])
        when "jil_docs"   then jil_docs(args["topic"])
        when "check"      then check(args)
        when "propose"    then JilDrafts.propose!(@draft, args)
        else { error: "there's no tool called #{call[:name]}" }
        end
      )
      result.is_a?(String) ? result : JSON.generate(result)
    rescue StandardError => e
      Rails.logger.warn("[JilDrafts::Drafter] #{call[:name]} failed: #{e.class}: #{e.message}")
      JSON.generate(error: "#{e.class}: #{e.message}")
    end

    def tasks
      @user.tasks.where(archived_at: nil)
    end

    def find_tasks(query)
      scope = tasks.order(:tree_order, :id)
      if query.present?
        like  = "%#{Task.sanitize_sql_like(query.to_s)}%"
        scope = scope.where("name ILIKE :q OR listener ILIKE :q OR code ILIKE :q", q: like)
      end
      found = scope.limit(FIND_LIMIT).map { |task|
        { id: task.id, name: task.name, listener: task.listener, cron: task.cron, enabled: task.enabled }
      }
      { tasks: found, more: scope.count > FIND_LIMIT }
    end

    def read_task(id)
      task = tasks.find_by(id: id)
      return { error: "no active task of theirs has id #{id.inspect}" } if task.nil?

      JilDrafts.snapshot(task).merge("id" => task.id, "function" => task.function?)
    end

    def jil_docs(topic)
      path = DOCS[topic.to_s]
      path ? Rails.root.join(path).read : { error: "topics: #{DOCS.keys.join(", ")}" }
    end

    def check(args)
      found = JilDrafts.check(@draft, args.slice("code", "listener", "cron"))
      found.merge(ok: found[:errors].empty?)
    end
  end
end
