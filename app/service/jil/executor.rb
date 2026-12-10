class Jil::Executor
  attr_accessor :user, :ctx, :lines, :input_data, :task, :execution, :broadcast_task, :caught

  # Type names a line can carry that answer to another Jil class.
  CLASS_ALIASES = {
    Object:                 :Global,
    Schedule:               :Schedule,
    ScheduleData:           :Schedule,
    Contact:                :Contact,
    ContactData:            :Contact,
    ActionEvent:            :ActionEvent,
    ActionEventData:        :ActionEvent,
    Agenda:                 :Agenda,
    AgendaData:             :Agenda,
    AgendaItem:             :AgendaItem,
    AgendaItemData:         :AgendaItem,
    AgendaSchedule:         :AgendaSchedule,
    AgendaScheduleData:     :AgendaSchedule,
    Chore:                  :Chore,
    ChoreData:              :Chore,
    ChoreCompletionData:    :Chore,
    Timer:                  :Timer,
    TimerData:              :Timer,
    TimerPage:              :TimerPage,
    TimerPageButtonData:    :TimerPage,
    Monitor:                :Monitor,
    MonitorData:            :Monitor,
    PushNotification:       :PushNotification,
    PushNotificationData:   :PushNotification,
    PushNotificationButton: :PushNotification,
    Prompt:                 :Prompt,
    PromptQuestion:         :Prompt,
    Hash:                   :Hash,
    Keyval:                 :Hash,
    String:                 :String,
    Text:                   :String,
    Numeric:                :Numeric,
    Slider:                 :Numeric,
  }.freeze

  # Types whose values are cast as a Hash.
  HASH_CASTS = %i[
    ScheduleData
    ContactData
    ActionEventData
    MonitorData
    PushNotification
    PromptQuestion
    AgendaData
    AgendaItemData
    AgendaScheduleData
    TimerData
    TimerPageButtonData
    ChoreCompletionData
    TeslaStartOptions
  ].freeze

  # Every type name a line can carry that already means something to Jil, so
  # none can be taken by a class a person defines.
  def self.taken_class_names
    (CLASS_ALIASES.keys + HASH_CASTS + %i[Any Global None]).to_set(&:to_s)
  end

  # def self.async_trigger(user, trigger, trigger_data={}, at: nil)
  #   ::User.ids_of(user).each do |user_id|
  #     ::ScheduledTrigger.create!(
  #       user_id: user_id,
  #       execute_at: at || ::Time.current,
  #       trigger: trigger,
  #       data: ::Trigger.parse_trigger_data(trigger_data),
  #     )
  #   end

  #   if at.blank?
  #     ::JilTriggerWorker.perform_async(user_ids, trigger, trigger_data)
  #   else
  #     ::Jil::Schedule.add_schedules(user_ids, at, trigger, trigger_data)
  #   end
  # end

  def self.trigger(user, trigger, raw_trigger_data={}, auth: :trigger, auth_id: nil)
    # An undo putting things back keeps the bus quiet; see Undo::VIEW_TRIGGERS.
    return [] if ::Undo.suppressed?(trigger)

    # A monitor refresh (an Upcoming recompute, a status-ring rebroadcast, …) is
    # idempotent — it recomputes from current state — so inside a running chain it
    # is deferred and deduped by payload, then flushed once at the end from the
    # FINAL state (RefreshCoalescer). Outside a chain nothing is active and it runs
    # inline. Everything else triggers inline as always.
    if trigger.to_s == "monitor" && ::Jil::RefreshCoalescer.active? &&
        !immediate_monitor?(raw_trigger_data)
      ::Jil::RefreshCoalescer.register([user&.id, raw_trigger_data]) {
        run_trigger(user, trigger, raw_trigger_data, auth: auth, auth_id: auth_id)
      }
      return []
    end

    run_trigger(user, trigger, raw_trigger_data, auth: auth, auth_id: auth_id)
  end

  # Live status feeds a person is watching change in real time — the Whisper
  # page and a board's status rings. They are cheap to recompute and must
  # flip the moment the state does, so they broadcast immediately rather than wait
  # for the end of a chain that is busy arming a run of schedules. The expensive
  # aggregate views (Upcoming and the like) are what coalescing is for.
  IMMEDIATE_MONITOR_CHANNELS = %w[whisper-durations board-rings].freeze

  def self.immediate_monitor?(data)
    return false unless data.is_a?(::Hash)

    channel = data[:channel] || data["channel"] || data[:id] || data["id"]
    IMMEDIATE_MONITOR_CHANNELS.include?(channel.to_s)
  end

  def self.run_trigger(user, trigger, raw_trigger_data={}, auth: :trigger, auth_id: nil)
    if trigger.blank?
      lines = caller.select { |line|
        line.include?(Rails.root.to_s) || line.include?("_scripts")
      }.map { |line|
        line.gsub(/^.*?#{Rails.root}/, "").gsub(/(app)?\/app\//, "app/").gsub(":in `", " `").gsub(
          /(:\d+) .*?$/, '\1'
        )
      }.join("\n")
      msg = "No trigger:```\n#{lines}\n```"
      msg += "\n\n```\n#{JSON.pretty_generate(raw_trigger_data)}\n```" if raw_trigger_data.present?
      SlackNotifier.notify(msg)
      return
    end

    PrettyLoggerSlices.log_trigger(trigger, raw_trigger_data) {
      dispatch_trigger(user, trigger, raw_trigger_data, auth: auth, auth_id: auth_id)
    }
  end

  def self.dispatch_trigger(user, trigger, raw_trigger_data, auth:, auth_id:)
    trigger_data = ::Tokenizing::TriggerData.parse(raw_trigger_data, as: user)

    # Buddy conditional reminders ride the same event bus as Jil tasks.
    # Bails in one hash lookup for any non-watchable scope, so this is
    # free on the hot path.
    ::Buddy::WatchMatcher.dispatch(user, trigger, raw_trigger_data)

    # Terminal `watch <listener>` sessions ride the same bus. Cheap: one cache
    # read, then bail unless a live terminal is watching this scope.
    ::TerminalWatch.dispatch(user, trigger, trigger_data)

    # Write down what this payload looks like, so a custom watch can be written
    # against fields that exist rather than guessed ones. Also one cache read on
    # the hot path — it persists at most once per scope per six hours, and it
    # keeps the shape, never the values.
    ::Buddy::TriggerShapes.observe(user, trigger, raw_trigger_data)

    # Record links — chore <-> event <-> list item <-> agenda. This replaces the
    # Jil tasks that used to do it (362, 363, 365, 366, 370, 374, 382, 383,
    # 416), and it sits HERE rather than on the models because two controllers
    # and Jarvis::Log fire :event and :item directly, around the model hooks.
    # One set lookup for any scope that can't be linked.
    ::RecordLinks::Propagator.dispatch(user, trigger, raw_trigger_data)

    # The "Chores" list mirror, uphill half. An item typed onto that list is a
    # chore that needs doing; an item ticked off it is one that got done. Rides
    # the bus rather than the model for the same reason above — the list UI
    # ticks over a socket, and neither controller goes through ListItem.
    ::ChoreListSync.dispatch(user, trigger, raw_trigger_data)

    # A prompt Buddy posted into the thread as a form, answered or skipped
    # somewhere else. Settles that form so the thread stops offering a question
    # that's already been dealt with. One trigger-name comparison otherwise.
    ::Buddy::PromptDelivery.dispatch(user, trigger, raw_trigger_data)

    # An Amazon charge's note and the name on the delivery board are one name.
    # Renaming the row renames the note, typing a note renames the row, and the
    # categorization prompt fills its Notes box from the board at the moment it
    # is opened rather than the moment the alert arrived. One ownership check
    # and a string comparison for everything else on the bus.
    ::SimpleFin::AmazonNote.dispatch(user, trigger, raw_trigger_data)

    # The -15 minute pre-standup brief. A Jil task hangs the ScheduledTrigger
    # off the Tech Stand-Up agenda item so it follows the meeting when it moves;
    # what it fires is a Claude session, which is Rails' side of the fence.
    # One string comparison for every other trigger on the bus.
    ::ByteStandupPrep.dispatch(user, trigger, raw_trigger_data)

    # A state machine's next timer or `held for` moment has come. Nothing else
    # listens on that scope; one string comparison for every other trigger.
    ::StateMachines::Bus.dispatch(user, trigger, raw_trigger_data)

    user_tasks = user.accessible_tasks.active.enabled.ordered
    stopped = false
    user_tasks.by_listener(trigger).filter_map { |task|
      next if stopped

      ran = nil
      begin
        ran = task.match_run(trigger, trigger_data, auth: auth, auth_id: auth_id) && task
      rescue StandardError => e
        if Rails.env.production?
          Rails.logger.error("[Jil::Executor.trigger] Task##{task.id} #{e.class}: #{e.message}")
          ::Jil::Errors.report(e, task: task, user: user)
        else
          load("/Users/zoro/.pryrc")
          source_puts "[#{e.class}] #{e.message}".red
          source_puts focused_backtrace($is_ocs ? e : e.backtrace).join("\n").grey
        end
        nil
      end
      ran&.tap { stopped = true if ran.stop_propagation? }
    }.tap { |_tasks|
      # After the tasks, so whatever they asked in answer to a prompt is
      # already holding the morning briefing by the time this looks.
      ::Buddy::BriefingHold.dispatch(user, trigger, raw_trigger_data)
      next if stopped

      case trigger.to_sym
      when :command
        trigger_data.deep_symbolize_keys!
        words = trigger_data[:words] || trigger_data.dig(:command, :words)
        ::Jarvis.command(user, words)
      when :broadcast
        data = trigger_data.respond_to?(:deep_symbolize_keys) ? trigger_data.deep_symbolize_keys : {}
        text = data[:text] || data.dig(:broadcast, :text)
        channel = (data[:channel] || data.dig(:broadcast, :channel))&.to_sym
        if text.present? && channel.present?
          ::Jarvis.broadcast(user, text, channel)
          if data[:add_to_list] || data.dig(:broadcast, :add_to_list)
            user.default_list&.add_items(name: text)
          end
        end
      end
    }
  end

  # Used for directly executing code via UI
  def self.async_call(user, code, input_data={}, task: nil, auth: nil, auth_id: nil, trigger_scope: nil)
    # Might need to serialize objects into GID
    ::JilExecuteWorker.perform_async(user.id, code, input_data, task&.id, auth, auth_id, trigger_scope)
  end

  # Every execution belongs to an interaction. Inside one it joins it; with
  # nothing open (a cron run, a webhook) it opens a background one named for
  # what started it.
  #
  # A task only names an action it opened or one a person ran it by name. A
  # listener firing inside someone's list tick is not what they did - "undo"
  # would say "All Lists Auto Remover" - so that action keeps its own name,
  # or is named by the first thing it changed.
  def self.call(user, code, input_data={}, task: nil, auth: nil, auth_id: nil, trigger_scope: nil, broadcast_task: nil)
    source = ::Interaction.source_for_auth(auth)
    label = task&.name if ::Interaction.current.nil? || auth.to_s == "run"
    ::Interaction.open(user, source: source, label: label) {
      new(
        user, code, input_data,
        task: task, auth: auth, auth_id: auth_id, trigger_scope: trigger_scope,
        broadcast_task: broadcast_task
      ).execute_all
    }
  end

  def initialize(user, code, input_data={}, task: nil, auth: nil, auth_id: nil, trigger_scope: nil, broadcast_task: nil)
    # @debug = true && !Rails.env.production?
    load("/Users/zoro/.pryrc") if @debug

    @user = user
    @task = task
    @broadcast_task = broadcast_task || task
    @watched = true
    @ctx = { vars: {}, return_val: nil, state: :running, output: [] }
    # External entrypoints (controller + Sidekiq JSON roundtrip) deliver
    # string keys; internal Custom.X calls deliver symbol keys. Normalize so
    # Global.params / Global.functionParams (which dig symbols) work either way.
    # Listener triggers pass AR records (Jilable.with_jil_attrs returns self) —
    # leave those untouched so Global.input_data().notes() etc. still work.
    @input_data = input_data || {}
    @input_data = @input_data.with_indifferent_access if @input_data.is_a?(::Hash)
    payload = ::ExecutionPayload.create(
      code: code, ctx: @ctx, input_data: ::Tokenizing::TriggerData.serialize(input_data),
    )
    @execution = ::Execution.create(
      user: user, task: task, payload: payload,
      auth_type: auth, auth_type_id: auth_id, trigger_scope: trigger_scope&.to_s,
      interaction_id: ::Interaction.current_id
    )
    @lines = ::Jil::Parser.from_code(code)
  end

  def result
    @ctx[:return_val]
  end

  def store_progress(attrs={})
    @execution.payload&.update(ctx: @ctx.except(:vars))
    @execution.update(attrs) if attrs.any?
  end

  def broadcast!
    data = {
      line:      @ctx[:line],
      error:     @ctx[:error] || [],
      output:    @ctx[:output] || [],
      state:     @ctx[:state],
      result:    @ctx[:return_val],
      timestamp: @execution&.last_completion_time || "Waiting...",
    }
    ::TasksChannel.send_to(@user, @execution&.task&.uuid || :new, data)
  end

  # The per-line broadcast only lights up the running line in an open editor, and a
  # long task runs thousands of lines — one Redis publish each. The opening broadcast
  # returns how many subscribers received it, so a run nobody is watching skips the
  # rest. The final broadcast always goes out, so an editor opened mid-run still
  # gets the result. Adapters that don't report a count (test, async) stay watched.
  def watched?(delivered)
    !delivered.is_a?(::Integer) || delivered.positive?
  end

  # Every execution is one coalescing unit (RefreshCoalescer): the OUTERMOST call
  # owns the buffer, so a view-refresh raised anywhere in the chain this execution
  # spawns is deduped and flushed once when it finishes, rather than recomputed on
  # every schedule write.
  def execute_all
    ::Jil::RefreshCoalescer.coalesce {
      Time.use_zone(@user.timezone) {
        @execution.task&.update(last_trigger_at: Time.current)
        @watched = watched?(broadcast!)
        @ctx[:time_start] = Time.current
        state = :started
        begin
          execute_block(@lines)
          state = :success
        rescue StandardError => e
          @ctx[:error] = "[#{@ctx[:line]}] [#{e.class}] #{e.message}"
          @ctx[:error_line] = e.backtrace.find { |l| l.include?("/app/") }
          state = :failed
          ::Jil::Errors.report(e, task: @execution.task, user: @user, execution: @execution, line: @ctx[:line])
        ensure
          @ctx[:state] = :complete
          @ctx[:time_complete] = Time.current
          store_progress(finished_at: @ctx[:time_complete], status: state)
          @execution.task&.update(last_status: state)
        end
        broadcast!
        self
      }
    }
  end

  def execute_block(lines, current_ctx={})
    current_ctx[:break] = false
    current_ctx[:next] = false

    last_line_val = nil
    Array.wrap(lines).each do |line|
      break unless @ctx[:state] == :running
      next if current_ctx[:break] || current_ctx[:next]
      next if line.commented? || line.inline_comment?

      execute_line(line, current_ctx).tap { |line_val|
        # TODO: We don't need to break these down into hash - just keep the object references in the hash instead
        @ctx[:vars][line.varname.to_sym] = line_val
        last_line_val = line_val[:value]
        if @debug
          str = "#{line.varname} = #{line.objname}.#{line.methodname}(#{line.args.join(", ")})::#{line.cast}"
          source_puts "\e[37m#{str} → #{line_val[:value].inspect}"
        end
      }
    end
    last_line_val
  end

  def execute_line(line, current_ctx={})
    @ctx[:line] = line.varname
    broadcast! if @watched
    klass = (
      if line.objname.match?(/^[A-Z]/) # upcase for class or downcase for instance
        klass_from_obj(line.objname)
      else
        raise ::Jil::ExecutionError, "Variable not found: [#{line.objname}]" unless @ctx&.dig(:vars)&.key?(line.objname.to_sym)

        klass_from_obj(@ctx.dig(:vars, line.objname.to_sym))
      end
    )
    obj = klass.new(self, current_ctx || @ctx)
    value = obj.base_execute(line)
    # An exit or return somewhere inside this line ended the run, and what the
    # line handed back is that signal rather than anything its cast describes.
    value = cast(value, line.cast, current_ctx) if @ctx[:state] == :running

    {
      class: line.cast,
      value: value,
    }.tap { |line_val|
      if line.shown?
        @ctx[:output] << "[#{line.varname}][#{line_val[:class]}]#{::Jil::Methods::String.new(self, @ctx).cast(line_val[:value]).gsub(
          /^"|"$/, ""
        )}"
      end
    }
  end

  def enumerate_hash(hash, method)
    lctx = { break: false, next: false, state: :running, line: @ctx[:line] }
    hash.each_with_index.send(method) { |(key, val), idx|
      if idx > 1000
        # This should be able to be increased on some functions.
        raise ::Jil::ExecutionError, "Too many Hash iterations!"
      end
      break unless @ctx[:state] == :running
      break unless lctx[:state] == :running
      break if lctx[:break]

      lctx[:key] = key
      lctx[:value] = val
      lctx[:index] = idx

      yield(lctx)
    }
  end

  def enumerate_array(array, method)
    lctx = { break: false, next: false, state: :running, line: @ctx[:line] }
    array.each_with_index.send(method) { |val, idx|
      if idx > 1000
        # This should be able to be increased on some functions.
        raise ::Jil::ExecutionError, "Too many Array iterations!"
      end
      break unless @ctx[:state] == :running
      break unless lctx[:state] == :running
      break if lctx[:break]

      lctx[:value] = val
      lctx[:index] = idx

      yield(lctx)
    }
  end

  def enumerate_loop
    lctx = { break: false, next: false, state: :running, line: @ctx[:line] }
    idx = -1
    last_val = nil
    loop do
      idx += 1
      if idx > 1000
        # This should be able to be increased on some functions.
        raise ::Jil::ExecutionError, "Too many Array iterations!"
      end
      # source_puts "#{idx} → #{lctx}" if @debug
      break unless @ctx[:state] == :running
      break unless lctx[:state] == :running
      break if lctx[:break]

      lctx[:value] = idx
      lctx[:index] = idx

      last_val = yield(lctx)
    end
    last_val
  end

  def cast(value, type=nil, current_ctx={})
    case type
    when nil then magic_cast(value)
    when :Any, :Global then value
    when :None then nil
    when *HASH_CASTS then cast(value, :Hash)
    else klass_from_obj(type).new(self, current_ctx || @ctx).cast(value)
    end
  end

  def klass_from_obj(obj)
    klass_name = obj.to_sym if obj.is_a?(::Symbol) || obj.is_a?(::String)
    klass_name = obj[:class] if obj.is_a?(::Hash)
    klass_name = CLASS_ALIASES.fetch(klass_name || obj.cast.to_sym) { klass_name || obj.class.to_sym }
    return ::Jil::Methods::StateObject if user_class_names.include?(klass_name.to_s)

    "::Jil::Methods::#{klass_name}".constantize
  rescue NameError
    raise ::Jil::ExecutionError, "Class does not exist: `#{klass_name}`"
  end

  # The classes this person defined (StateMachines), looked up once a run.
  def user_class_names
    @user_class_names ||= @user ? ::JilClass.where(user_id: @user.id).pluck(:name).to_set : Set.new
  end

  def magic_cast(value)
    return value unless value.is_a?(::String)

    YAML.safe_load(value, permitted_classes: [::Symbol], aliases: true)
  rescue StandardError
    value
  end
end
