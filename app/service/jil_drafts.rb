# Buddy writing and changing someone's Jil tasks, with their approval.
#
# Buddy talks on a small model, and Jil is easy to get subtly wrong, so Buddy
# only hands the request over (Buddy::Tools change_jil_task). A stronger model
# drafts it in a session of its own on the Mini (Drafter), reading their real
# tasks for how things are done, and checks every draft (Check) before it
# proposes anything. The proposal arrives in the thread as a card with the
# diff (Card); nothing changes until they approve it, and an approved change is
# a Buddy activity like any other, so it can be undone.
#
# The drafting session stays open after that, so a reply to the card ("also
# do it on Sundays") goes back to the session that already knows the change.
# It's let go the day after the next one, once the change is settled.
module JilDrafts
  module_function

  # The session is forgotten at this hour, on the day after the change was
  # settled has passed in full: settled on a Tuesday, gone early Thursday.
  CLOSE_HOUR = 4
  CLOSE_AFTER_DAYS = 2

  # Said in the brief of a task written for a change that isn't deployed yet.
  UNSHIPPED = "This goes with a change that isn't deployed yet. The schema you were given is " \
              "that change's own, so use what it adds where the brief needs it. They can " \
              "approve it once the change is live.".freeze

  # `branch_schema` is a feature build's own schema.txt, when the task is
  # written for a change on its branch: the session drafts and checks against
  # it, so the task can use the Jil that change adds.
  def start!(user:, conversation:, request:, task: nil, task_hint: nil, branch_schema: nil)
    draft = JilDraft.create!(
      user:              user,
      byte_conversation: conversation,
      task:              task,
      request:           request,
      branch_schema:     branch_schema,
      status:            :drafting,
    )
    JilDraftWorker.perform_async(draft.id, brief(draft, task_hint))
    draft
  end

  # A change handed over by name rather than by record: Buddy's
  # change_jil_task, or a Claude session on the Mini (`bin/jil-draft`). A name
  # that matches nothing exactly still goes along as the hint, and the drafter
  # looks through their tasks itself.
  def hand_over!(user:, conversation:, request:, task_words: nil, branch_schema: nil)
    words = task_words.to_s.strip.presence
    start!(
      user:          user,
      conversation:  conversation,
      request:       request,
      task:          find_task(user, words),
      task_hint:     words,
      branch_schema: branch_schema,
    )
  end

  # Their active task by id or by exact name, any case.
  def find_task(user, words)
    words = words.to_s.strip
    return nil if words.empty?

    tasks = user.tasks.where(archived_at: nil)
    task  = tasks.find_by(id: words) if words.match?(/\A\d+\z/)
    task || tasks.where("LOWER(name) = ?", words.downcase).first
  end

  # More for the session to work on: a reply to its card or its question, or
  # Buddy passing on what they said.
  def follow_up!(draft, text)
    draft.with_lock {
      # A forgotten session is started again under a new id; the worker hands
      # it what came before (Drafter#recap). Its other drafts move with it, so
      # the new session can still revise them.
      if draft.closed?
        fresh = SecureRandom.uuid
        draft.family.where.not(id: draft.id).update_all(session_id: fresh) # rubocop:disable Rails/SkipsModelValidations
        draft.session_id = fresh
      end
      draft.update!(status: :drafting, close_at: nil, closed_at: nil, error: nil)
    }
    JilDraftWorker.perform_async(draft.id, text.to_s)
    draft
  end

  # What the session is first handed. Everything it needs to know beyond this
  # it looks up itself.
  def brief(draft, task_hint=nil)
    task = draft.task
    about = (
      if task
        "It's about their task ##{task.id} \"#{task.name}\"."
      elsif task_hint.present?
        "They called the task \"#{task_hint}\". Find it with find_tasks, or make it new if " \
          "nothing matches."
      else
        "No task was named: find the one they mean, or make a new one."
      end
    )
    [
      "The brief:\n#{draft.request}",
      about,
      (UNSHIPPED if draft.branch_schema.present?),
    ].compact.join("\n\n")
  end

  # The session's proposal, checked and posted as a card. `{ok:, errors:,
  # warnings:, draft_id:}` for the session to read back.
  #
  # `draft` is the one the session was opened for. A proposal about another
  # task becomes a draft of its own in the same session, with its own card,
  # so a request that touches several tasks is drafted once by a session that
  # knows every part of it.
  def propose!(draft, args)
    args   = args.to_h.stringify_keys
    action = args["action"].to_s
    return problem("action must be create, update or delete") unless JilDraft.actions.key?(action)

    task = nil
    if action != "create"
      task = draft.user.tasks.where(archived_at: nil).find_by(id: args["task_id"])
      return problem("no active task of theirs has id #{args["task_id"].inspect}") if task.nil?
    end

    draft = target_draft(draft, args, task)
    return problem("no draft #{args["draft_id"].inspect} in this session") if draft.nil?

    attrs  = fields(args)
    before = task ? snapshot(task) : {}
    after  = before.merge(attrs)
    if action == "create"
      return problem("a new task needs a name and code") if after["name"].blank? || after["code"].blank?
      return problem("they already have a task named #{after["name"].inspect}") if name_taken?(draft.user, after["name"])
    elsif action == "update"
      attrs = attrs.reject { |key, value| before[key] == value }
      return problem("that's the task exactly as it is: nothing changes") if attrs.empty?
    else
      attrs = {}
    end

    found = action == "delete" ? { errors: [], warnings: [] } : check(draft, after)
    return { ok: false, errors: found[:errors], warnings: found[:warnings] } if found[:errors].any?

    Card.supersede!(draft) if draft.status_proposed?
    draft.update!(
      status:      :proposed,
      action:      action,
      task:        task,
      proposal:    attrs,
      before:      before,
      summary:     args["summary"].to_s.strip.presence,
      question:    nil,
      error:       nil,
      proposed_at: Time.current,
    )
    Card.post!(draft)
    { ok: true, errors: [], warnings: found[:warnings], draft_id: draft.id }
  end

  # Which draft in the session a proposal belongs to: the one it names, the
  # one already open for the same task (or the same new task's name), the
  # session's own draft while it has proposed nothing, or a new one beside it.
  def target_draft(draft, args, task)
    family = draft.family.order(:id).to_a
    return family.find { |each| each.id == args["draft_id"].to_i } if args["draft_id"].present?

    open = family.reject { |each| each.settled? && each != draft }
    match = (
      if task
        open.find { |each| each.task_id == task.id }
      else
        name = args["name"].to_s.squish.downcase
        open.find { |each| each.action_create? && each.title.squish.downcase == name }
      end
    )
    return match if match
    return draft if draft.proposed_at.nil?

    JilDraft.create!(
      user:              draft.user,
      byte_conversation: draft.byte_conversation,
      request:           draft.request,
      session_id:        draft.session_id,
      status:            :drafting,
    )
  end

  # A question the session ended on instead of a proposal.
  def ask!(draft, question)
    draft.update!(status: :asking, question: question)
    Card.note!(draft, question)
  end

  def fail!(draft, error)
    draft.update!(status: :failed, error: error.to_s.truncate(500))
    Card.note!(draft, "I couldn't finish drafting that: #{error.to_s.truncate(200)}", failed: true)
    schedule_close!(draft)
  end

  # Raises ArgumentError with a sentence for the card when it can't apply.
  def approve!(draft)
    draft.with_lock {
      raise ArgumentError, "It's #{draft.status} already." unless draft.status_proposed?
      if draft.task && snapshot(draft.task.reload) != draft.before.to_h
        raise ArgumentError, "The task changed since this was drafted. Reply here to have it redrafted."
      end

      require_live!(draft)

      ctx     = Buddy::ToolContext.new(draft.user, conversation: draft.byte_conversation)
      outcome = Buddy::Tools.dispatch(Buddy::Tools[:apply_jil_draft], { draft_id: draft.id }, ctx)
      raise ArgumentError, outcome[:error].to_s unless outcome[:ok]

      draft.update!(
        status:      :applied,
        decided_at:  Time.current,
        activity_id: outcome[:activity_id],
        task_id:     outcome.dig(:data, :task_id),
      )
    }
    settled!(draft)
  end

  # Nothing reaches a task that the deployed Jil can't run: a task written
  # against a branch's schema waits for that branch to be deployed.
  def require_live!(draft)
    return if draft.action_delete?

    errors = check(draft, draft.after, live: true)[:errors]
    return if errors.empty?

    if draft.session_schema.present?
      raise ArgumentError, "It uses Jil its change adds, which isn't deployed yet. Approve it " \
                           "once that's live. (#{errors.first})"
    end

    raise ArgumentError, "It doesn't pass the check any more: #{errors.first} Reply here to have " \
                         "it redrafted."
  end

  def reject!(draft)
    draft.with_lock {
      raise ArgumentError, "It's #{draft.status} already." unless draft.status_proposed?

      draft.update!(status: :rejected, decided_at: Time.current)
    }
    settled!(draft)
  end

  # Puts the task back the way it was before the approved change.
  def undo!(draft)
    draft.with_lock {
      raise ArgumentError, "Only an applied change can be undone." unless draft.status_applied?

      activity = BuddyActivity.find_by(id: draft.activity_id, user_id: draft.user_id)
      raise ArgumentError, "There's no record of applying it to undo." if activity.nil?

      begin
        activity.undo!
      rescue StandardError => e
        raise ArgumentError, e.message
      end
      draft.update!(status: :undone, decided_at: Time.current)
    }
    settled!(draft)
  end

  def settled!(draft)
    schedule_close!(draft)
    Card.repaint!(draft)
  end

  def schedule_close!(draft)
    at = close_time(draft.user)
    draft.update!(close_at: at)
    JilDraftCloseWorker.perform_at(at, draft.id)
  end

  def close_time(user, now: Time.current)
    zone = ActiveSupport::TimeZone[user.timezone.to_s] || Time.zone
    (now.in_time_zone(zone).to_date + CLOSE_AFTER_DAYS).in_time_zone(zone).change(hour: CLOSE_HOUR)
  end

  # Lets the session go once it's due. A follow-up since then took `close_at`
  # away or moved it, and leaves this run nothing to do. A Mini that can't be
  # reached is tried again in an hour.
  def close!(draft)
    return if draft.closed? || draft.close_at.nil? || draft.close_at > Time.current
    # Another change from the same session is still waiting on them, and its
    # own settling schedules the close.
    return if draft.family.any? { |each| !(each.settled? || each.status_failed?) }

    begin
      Session.new(draft.session_id).forget!
    rescue Session::Failed => e
      Rails.logger.warn("[JilDrafts] couldn't forget draft #{draft.id}'s session: #{e.message}")
      return JilDraftCloseWorker.perform_in(1.hour, draft.id)
    end
    draft.family.where(closed_at: nil).update_all(closed_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
  end

  # The draft a message is the card or a note for, or a reply was sent to.
  def replied_to(user, message)
    id = message&.metadata.to_h["jil_draft_id"]
    id.present? ? JilDraft.find_by(user: user, id: id) : nil
  end

  def sent_to_draft?(message)
    message.outbound? && message.metadata.to_h["jil_draft_id"].present?
  end

  # The task's columns a draft compares and restores, as plain values.
  def snapshot(task)
    JilDraft::FIELDS.index_with { |field| task.public_send(field) }.transform_values { |value|
      value.is_a?(String) ? value : value.as_json
    }.compact
  end

  def fields(args)
    args.slice(*JilDraft::FIELDS).filter_map { |key, value|
      next if value.nil?

      [key, key == "enabled" ? ActiveModel::Type::Boolean.new.cast(value) : value.to_s]
    }.to_h
  end

  # Checked against the schema its session drafts with, or against the
  # deployed one when `live` is set.
  def check(draft, after, live: false)
    Check.call(
      draft.user,
      code:     after["code"],
      listener: after["listener"],
      cron:     after["cron"],
      schema:   (draft.session_schema unless live),
    )
  end

  def name_taken?(user, name)
    user.tasks.where(archived_at: nil).exists?(["LOWER(name) = ?", name.to_s.downcase.strip])
  end

  def problem(text)
    { ok: false, errors: [text], warnings: [] }
  end
end
