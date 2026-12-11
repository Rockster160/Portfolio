module Familiar
  # An editable form posted into a conversation, and the submit that runs
  # the talent behind it.
  #
  # The third shape of conversation action, after the proposal checklist and the manage
  # list. A checkbox can only say yes to what Familiar already decided; a form lets
  # Familiar fill in its best guess and hands the person every value to correct
  # before anything happens. That is what makes guessing safe, and guessing is
  # what makes a multi-field prompt answerable in one exchange instead of four.
  #
  # Lives on its OWN message rather than under Familiar's reply, because a message
  # carries a single `action_request_id` and a turn can produce both a checklist
  # and a form. Same reasoning ReminderList used.
  #
  # The client contract is the message metadata (see Message#as_wire); the
  # ConversationAction stores what the SERVER needs to re-derive the form on submit —
  # deliberately not the posted fields, since a form that validates itself
  # against the copy the browser sent back validates nothing.
  module FormAction
    module_function

    TALENT_NAME = "familiar_form".freeze

    # The key of the button that submits the form's VALUES. Every other button
    # in the footer runs a different talent and ignores the fields entirely —
    # see `actions:` on a talent's form spec.
    SUBMIT_KEY = "submit".freeze

    # Long, for the same reason a proposal checklist is: this sits in the thread
    # and someone may come back to it. The 10-minute ConversationAction default is tuned
    # for a Claude hook blocking on a decision, and made checkboxes silently 409.
    TTL = 3.days

    # A form whose spec `ticks:` runs its refresh step this often while it
    # waits, and never for longer than TICK_FOR after it was posted.
    TICK_EVERY = 1.minute
    TICK_FOR   = 1.day

    # Build the form and post it. Returns the ConversationAction, or nil when the
    # talent can't produce one (its `fields` proc is also its resolver — a summons that
    # has since been answered raises there rather than posting an empty form).
    def post!(user:, conversation:, talent:, payload:, merge_key: nil, deferred: [], vars: {})
      spec = talent[:form]
      return nil if spec.nil?

      ctx     = Familiar::TalentContext.new(user, conversation: conversation)
      fields  = Familiar::FormFields.normalize(spec[:fields].call(payload, ctx))
      # A form with no fields is still a real question when its footer carries
      # the answers — a yes/no, or one button per option. Only a form with
      # neither fields nor buttons has nothing to ask.
      return nil if fields.empty? && Array(spec[:actions]).empty?

      named   = spec[:title]
      title   = (named.respond_to?(:call) ? named.call(payload, ctx) : named).to_s
      message = post_message(user, conversation, title.presence || talent[:name].to_s.tr("_", " "))

      action = ConversationAction.create!(
        user:         user,
        conversation: conversation,
        message:      message,
        kind:         :custom,
        talent_name:  TALENT_NAME,
        multi_select: false,
        buttons:      fields.map { |f| f.transform_keys(&:to_s) },
        talent_input: {
          "talent_name" => talent[:name].to_s,
          "payload"     => stringify(payload),
          "merge_key"   => merge_key,
          "deferred"    => deferred,
          # Values collected before this form, so a step after it can still use
          # them. Rides with the queue, not with the form.
          "vars"        => stringify(vars),
          # What this form has to hear before the queue behind it runs. Stored
          # on the gate like the relay path does it, so advance_queue! finds it
          # in one place whichever kind of question was asked.
          **Familiar::AnswerCondition.build(
            var: payload[:var], is: payload[:continue_if],
          ).then { |c| c ? { "continue_if" => c } : {} },
        },
        expires_at:   TTL.from_now,
      )

      message.update!(metadata: message.metadata.merge(wire(action, fields, spec)))
      broadcast(user, message.reload)
      # An earlier form for the same thing is a question they no longer need to
      # answer — re-asking a prompt with better values shouldn't leave two of it.
      Familiar::Supersede.replace!(action: action, keys: [merge_key])
      schedule_tick!(action)
      action
    rescue StandardError => e
      Familiar::Errors.report(section: "form_action.post", exception: e, user: user)
      nil
    end

    # Run the talent with what the person actually sent.
    #
    # `key` names which footer button was tapped. The default one submits the
    # VALUES and runs the form's own talent; any other runs the talent that button
    # declares and never looks at the fields — a Skip must not fail validation
    # on the boxes it exists to leave empty.
    #
    # Returns { ok:, errors: } — errors render under the form so they can fix and
    # resend rather than losing what they typed.
    def submit!(action, values:, key: nil)
      return { ok: false, errors: ["That form's already been sent."] } unless action.pending?
      return { ok: false, errors: ["That form has expired."] } if action.expires_at&.past?

      talent = Familiar::Talents[action.talent_input["talent_name"].to_s.to_sym]
      return { ok: false, errors: ["I can't run that one anymore."] } if talent.nil?

      # Resolved from the TALENT, like the fields are, so a forged key can only
      # ever name a button this form was actually posted with.
      choice = alternate(talent, key)
      return { ok: false, errors: ["I don't know that button."] } if choice.nil? && !primary?(key)

      user     = action.user
      deferred = []
      outcome  = nil

      action.with_lock do
        # Re-read inside the lock so a double-tap can't run the talent twice.
        action.reload
        next unless action.pending?

        outcome = while_submitting(action) {
          choice ? run_alternate(action, choice, user) : run(action, talent, values, user)
        }
        if outcome[:ok]
          action.state      = :decided
          action.decided_at = Time.current
          action.decision   = { "value" => outcome[:collected], "source" => "user", "action" => outcome[:key] }
          # An alternate leaves the fields alone — it didn't submit them, and
          # rewriting them would show a skipped summons as if it were answered.
          action.buttons    = outcome[:fields].map { |f| f.transform_keys(&:to_s) } if outcome[:fields]
          deferred          = Familiar::ProposalBuilder.claim_deferred(action)
          action.save!
        end
      end

      return { ok: false, errors: ["That form's already been sent."] } if outcome.nil?

      if outcome[:ok]
        finish!(action, outcome)
        # `captured` is what this form ADDED to the run - an ask_me answer the
        # steps behind it are waiting on. A form that captures nothing passes an
        # empty hash and the queue advances exactly as it always did.
        if deferred.any?
          Familiar::ProposalBuilder.advance_queue!(action, deferred, executed: true, captured: outcome[:captured] || {})
        end
      end

      outcome.slice(:ok, :errors)
    end

    # Forms whose talent is running RIGHT NOW on this thread.
    #
    # `answer_summons` invokes the very same `summons:complete` the app's own
    # page invokes, from inside the submit — so the external settler below comes
    # straight back at the form being submitted. Left alone, both would claim its
    # deferred queue off two copies of the row and run whatever was waiting
    # behind it twice. The submit is already settling it, so the settler stands
    # down.
    SUBMITTING = :familiar_form_submitting

    def while_submitting(action)
      open = Array(Thread.current[SUBMITTING])
      Thread.current[SUBMITTING] = open + [action.id]
      yield
    ensure
      Thread.current[SUBMITTING] = open
    end

    def submitting?(action)
      Array(Thread.current[SUBMITTING]).include?(action.id)
    end

    # Close a form because the thing it was asking about got settled somewhere
    # ELSE — the same summons answered on its own page, say. Nothing runs here;
    # the work has already happened, and this only brings the copy in the thread
    # into line with it.
    #
    # `values` are what the thing ended up holding, folded onto the fields so
    # the bubble shows the real answer rather than Familiar's guess. Omit them and
    # the fields are left exactly as they were, which is right for a skip: there
    # is no answer to show.
    #
    # Returns true if this closed it, false if it was already settled.
    def settle!(action, receipt:, values: nil, key: nil)
      return false unless action&.pending?
      return false if submitting?(action)

      fields   = nil
      deferred = []
      settled  = false

      action.with_lock do
        action.reload
        next unless action.pending?

        fields            = Familiar::FormFields.apply_values(action.buttons, values, user: action.user) if values
        action.state      = :decided
        action.decided_at = Time.current
        action.decision   = { "value" => values || {}, "source" => "app", "action" => key.to_s.presence }
        action.buttons    = fields.map { |f| f.transform_keys(&:to_s) } if fields
        deferred          = Familiar::ProposalBuilder.claim_deferred(action)
        action.save!
        settled = true
      end
      return false unless settled

      finish!(action, { key: key.to_s.presence, receipt: receipt, fields: fields })
      # Whatever was queued behind this form was waiting for the question to be
      # answered, not for the tap specifically. It has been.
      Familiar::ProposalBuilder.advance_queue!(action, deferred, executed: true, captured: {}) if deferred.any?
      true
    rescue StandardError => e
      Familiar::Errors.report(section: "form_action.settle", exception: e, user: action&.user)
      false
    end

    # Rebuild a pending form from the talent, as it would be posted now. A form
    # whose spec carries `refresh:` runs that first - the load step of a
    # summons, which is what fills in choices that are only known at the
    # moment it's opened. The fields are then read with no second load, since
    # that one just ran.
    #
    # `load: false` is a push: something else already changed what the form is
    # built from, so it is only read again. The browser decides what a push may
    # touch - never a value the person changed themselves.
    #
    # Returns the message, or nil when the form is no longer pending or the
    # talent can't build it any more.
    def refresh!(action, load: true)
      return nil unless action&.pending?

      talent = Familiar::Talents[action.talent_input.to_h["talent_name"].to_s.to_sym]
      spec = talent&.dig(:form)
      return nil if spec.nil?

      message = action.message
      return nil if message.nil?

      payload = action.talent_input.to_h["payload"].to_h.symbolize_keys
      ctx     = Familiar::TalentContext.new(action.user, conversation: action.conversation)
      spec[:refresh]&.call(payload, ctx) if load
      built  = Familiar::SummonsForm.without_load { spec[:fields].call(payload, ctx) }
      fields = Familiar::FormFields.normalize(built).map { |f| f.transform_keys(&:to_s) }
      named  = spec[:title]
      title  = (named.respond_to?(:call) ? named.call(payload, ctx) : named).to_s.presence

      action.update!(buttons: fields)
      form = message.metadata.to_h["form"].to_h.merge("fields" => fields)
      message.update!(body: title || message.body, metadata: message.metadata.merge("form" => form))
      broadcast(action.user, message.reload)
      message
    rescue StandardError => e
      # The fields proc is the resolver, so a summons answered somewhere else
      # raises here. That is a normal outcome every time an old form is shown,
      # not an error worth announcing.
      Rails.logger.warn("[Familiar::FormAction] refresh failed: #{e.class}: #{e.message}")
      nil
    end

    # Whether this form should still be ticking: waiting, posted under a day
    # ago, and its talent still saying it wants to.
    def ticking?(action)
      return false unless action&.talent_name == TALENT_NAME && action.created_at > TICK_FOR.ago
      return false unless ConversationAction.active.exists?(id: action.id)

      spec = Familiar::Talents[action.talent_input.to_h["talent_name"].to_s.to_sym]&.dig(:form)
      return false unless spec&.dig(:ticks) && spec[:refresh]

      payload = action.talent_input.to_h["payload"].to_h.symbolize_keys
      spec[:ticks].call(payload, Familiar::TalentContext.new(action.user, conversation: action.conversation)) == true
    rescue StandardError => e
      Rails.logger.warn("[Familiar::FormAction] ticking? failed: #{e.class}: #{e.message}")
      false
    end

    # The next tick, only when there should be one. It is the only way a tick
    # gets scheduled, so nothing runs for a form that has nothing live on it.
    def schedule_tick!(action)
      FamiliarFormTickWorker.perform_in(TICK_EVERY, action.id) if ticking?(action)
    end

    # The refresh step on its own. What it changes reaches the form as a push,
    # so there is nothing to repaint here.
    def tick!(action)
      spec    = Familiar::Talents[action.talent_input.to_h["talent_name"].to_s.to_sym]&.dig(:form)
      payload = action.talent_input.to_h["payload"].to_h.symbolize_keys
      spec[:refresh].call(payload, Familiar::TalentContext.new(action.user, conversation: action.conversation))
    end

    # The tick waiting on a form that has stopped waiting - answered, skipped,
    # replaced, dismissed, expired or deleted.
    def stop_tick!(action_id)
      ::Sidekiq::ScheduledSet.new.each do |job|
        job.delete if job.klass == FamiliarFormTickWorker.name && Array(job.args).first == action_id
      end
    rescue StandardError => e
      Rails.logger.warn("[Familiar::FormAction] stop_tick! failed for #{action_id}: #{e.class}: #{e.message}")
    end

    # Every form still waiting on this summons, rebuilt from it as it is now.
    def push_summons!(summons)
      scope = summons.user.conversation_actions.active.where(talent_name: TALENT_NAME)
      scope = scope.where("talent_input @> ?", { talent_name: :answer_summons, payload: { id: summons.id } }.to_json)
      scope.find_each { |action| refresh!(action, load: false) }
    end

    class << self
      private

      def primary?(key)
        key.blank? || key.to_s == SUBMIT_KEY
      end

      def alternate(talent, key)
        return nil if primary?(key)

        Array(talent.dig(:form, :actions)).find { |choice| choice[:key].to_s == key.to_s }
      end

      # A footer button that isn't the submit. It runs a DIFFERENT talent against
      # the payload this form was posted with — skip_summons against the summons
      # id the form is for — so the fields play no part, and neither does
      # whatever the browser sent along with the tap.
      def run_alternate(action, choice, user)
        talent = Familiar::Talents[choice[:talent].to_sym]
        return { ok: false, errors: ["I can't run that one anymore."] } if talent.nil?

        payload = (action.talent_input["payload"] || {}).symbolize_keys
        ctx     = Familiar::TalentContext.new(user, conversation: action.conversation)
        args    = choice[:payload].respond_to?(:call) ? choice[:payload].call(payload, ctx) : payload

        confirm  = talent[:confirm].call(args, ctx)
        resolved = args.merge(confirm[:resolved] || {})

        proposal = { "id" => nil, "payload" => stringify(resolved), "talent_name" => talent[:name].to_s }
        exec_ctx = Familiar::TalentContext.new(user, proposal: proposal, conversation: action.conversation)
        result   = Familiar::Talents.dispatch(talent, resolved, exec_ctx)
        return { ok: false, errors: [result[:error].to_s.presence || "That didn't go through."] } unless result[:ok]

        {
          ok:        true,
          key:       choice[:key].to_s,
          collected: {},
          captured:  {},
          receipt:   safely { talent[:receipt].call(result[:data], exec_ctx) }.to_s.presence || "Done ✓",
        }
      rescue StandardError => e
        Rails.logger.warn("[Familiar::FormAction] #{choice[:key]} failed: #{e.class}: #{e.message}")
        { ok: false, errors: [e.message.to_s.truncate(200)] }
      end

      # Rebuild the field list from the TALENT, never from what was posted, then
      # validate against that. The browser's copy is a rendering of the form, not
      # the form — and a summons can also have changed since it was posted.
      def run(action, talent, values, user)
        spec    = talent[:form]
        payload = (action.talent_input["payload"] || {}).symbolize_keys
        ctx     = Familiar::TalentContext.new(user, conversation: action.conversation)
        fields  = Familiar::FormFields.normalize(spec[:fields].call(payload, ctx))

        collected, errors = Familiar::FormFields.collect(fields, values, keep_blanks: spec[:keep_blanks] == true)
        return { ok: false, errors: errors } if errors.any?

        merged = payload.merge(spec[:arg].to_sym => collected)
        # The talent's own confirm is still the authority on whether this can
        # happen — the form only guarantees the SHAPE is right.
        confirm  = talent[:confirm].call(merged, ctx)
        resolved = merged.merge(confirm[:resolved] || {})

        proposal = { "id" => nil, "payload" => stringify(resolved), "talent_name" => talent[:name].to_s }
        exec_ctx = Familiar::TalentContext.new(user, proposal: proposal, conversation: action.conversation)
        result   = Familiar::Talents.dispatch(talent, resolved, exec_ctx)
        return { ok: false, errors: [result[:error].to_s.presence || "That didn't go through."] } unless result[:ok]

        {
          ok:        true,
          key:       SUBMIT_KEY,
          collected: collected,
          # A talent that exists to collect a value says so by returning
          # `captured:` from its execute; everything else returns nothing here
          # and the run's variables are untouched.
          captured:  (result[:data].is_a?(Hash) ? result[:data][:captured] : nil) || {},
          fields:    Familiar::FormFields.apply_values(fields, collected, user: user),
          receipt:   safely { talent[:receipt].call(result[:data], exec_ctx) }.to_s.presence || "Sent ✓",
        }
      rescue StandardError => e
        Rails.logger.warn("[Familiar::FormAction] submit failed: #{e.class}: #{e.message}")
        { ok: false, errors: [e.message.to_s.truncate(200)] }
      end

      # Re-render the form as a read-only summary of what was sent.
      def finish!(action, outcome)
        message = action.message
        return if message.nil?

        form = (message.metadata["form"] || {}).merge(
          "status"  => "submitted",
          "receipt" => answered(message.metadata["form"], outcome) || outcome[:receipt],
          # Which button ended it, so the summary can say "Skipped it ✓" over
          # the values that never got sent rather than implying they were.
          "decided" => outcome[:key],
        )
        form["fields"] = outcome[:fields].map { |f| f.transform_keys(&:to_s) } if outcome[:fields]
        message.update!(metadata: message.metadata.merge("form" => form, "action_state" => "decided"))
        broadcast(action.user, message.reload)
      end

      # A yes/no sent from its own buttons settles saying which one, since its
      # box isn't drawn to show it.
      def answered(form, outcome)
        key = form.to_h["yes_no"]
        return if key.nil? || outcome[:key] != SUBMIT_KEY

        field = Array(outcome[:fields]).find { |f| f[:key].to_s == key }
        return if field.nil?

        "#{Familiar::FormFields.truthy?(field[:value]) ? "Yes" : "No"} ✓"
      end

      def wire(action, fields, spec)
        yes_no = Familiar::FormFields.yes_no(fields)
        {
          "talent_name"       => TALENT_NAME,
          "action_request_id" => action.request_id,
          "action_kind"       => "custom",
          "action_state"      => "pending",
          "action_expires_at" => action.expires_at&.iso8601,
          "form"              => {
            "fields"  => fields.map { |f| f.transform_keys(&:to_s) },
            "actions" => Familiar::FormFields.buttons(spec, yes_no: yes_no, fields: fields),
            # The question the buttons answer, which is then not drawn as a box.
            "yes_no"  => yes_no,
            "status"  => "pending",
            # Asked to rebuild itself when it's shown, and offers a button to.
            "refresh" => spec[:refresh].present?,
          }.compact,
        }
      end

      def post_message(user, conversation, body)
        conversation.messages.create!(
          user:         user,
          direction:    :inbound,
          state:        :delivered,
          body:         body,
          metadata:     { "kind" => "familiar_reply", "source" => "form" },
          delivered_at: Time.current,
        )
      end

      def stringify(hash)
        (hash || {}).each_with_object({}) { |(k, v), out|
          out[k.to_s] = v.is_a?(Time) ? v.iso8601 : v
        }
      end

      def safely
        yield
      rescue StandardError => e
        Rails.logger.warn("[Familiar::FormAction] proc raised: #{e.class}: #{e.message}")
        nil
      end

      def broadcast(user, message)
        MonitorChannel.broadcast_to(user, {
          id:      :familiar,
          channel: :familiar,
          data:    { kind: :message, message: message.as_wire },
        })
      end
    end
  end
end
