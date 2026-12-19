# The familiar writing and changing someone's spells, with their approval.
#
# The familiar talks on a small model, and Arcana is easy to get subtly wrong, so it
# only hands the request over (Familiar::Talents change_spell). A stronger model
# drafts it in a session of its own on the Mini (Drafter), reading their real
# spells for how things are done, and checks every draft (Check) before it
# proposes anything. The proposal arrives in the thread as a card with the
# diff (Card); nothing changes until they approve it, and an approved change is
# a familiar activity like any other, so it can be dispelled.
#
# The drafting session stays open after that, so a reply to the card ("also
# do it on Sundays") goes back to the session that already knows the change.
# It's let go the day after the next one, once the change is settled.
module Scribe
  module_function

  # The session is forgotten at this hour, on the day after the change was
  # settled has passed in full: settled on a Tuesday, gone early Thursday.
  CLOSE_HOUR = 4
  CLOSE_AFTER_DAYS = 2

  # Said in the brief of a spell written for a change that isn't deployed yet.
  UNSHIPPED = "This goes with a change that isn't deployed yet. The schema you were given is " \
              "that change's own, so use what it adds where the brief needs it. They can " \
              "approve it once the change is live.".freeze

  # `branch_schema` is a feature build's own schema.txt, when the spell is
  # written for a change on its branch: the session drafts and checks against
  # it, so the spell can use the Arcana that change adds.
  def start!(user:, conversation:, request:, spell: nil, spell_hint: nil, branch_schema: nil)
    draft = SpellDraft.create!(
      user:          user,
      conversation:  conversation,
      spell:         spell,
      request:       request,
      branch_schema: branch_schema,
      status:        :drafting,
    )
    ScribeWorker.perform_async(draft.id, brief(draft, spell_hint))
    draft
  end

  # A change handed over by name rather than by record: the familiar's
  # change_spell, or a Claude session on the Mini (`bin/spell-draft`). A name
  # that matches nothing exactly still goes along as the hint, and the drafter
  # looks through their spells itself.
  def hand_over!(user:, conversation:, request:, spell_words: nil, branch_schema: nil)
    words = spell_words.to_s.strip.presence
    start!(
      user:          user,
      conversation:  conversation,
      request:       request,
      spell:         find_spell(user, words),
      spell_hint:    words,
      branch_schema: branch_schema,
    )
  end

  # Their active spell by id or by exact name, any case.
  def find_spell(user, words)
    words = words.to_s.strip
    return nil if words.empty?

    spells = user.spells.where(archived_at: nil)
    spell  = spells.find_by(id: words) if words.match?(/\A\d+\z/)
    spell || spells.where("LOWER(name) = ?", words.downcase).first
  end

  # More for the session to work on: a reply to its card or its question, or
  # The familiar passing on what they said.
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
    ScribeWorker.perform_async(draft.id, text.to_s)
    draft
  end

  # What the session is first handed. Everything it needs to know beyond this
  # it looks up itself.
  def brief(draft, spell_hint=nil)
    spell = draft.spell
    about = (
      if spell
        "It's about their spell ##{spell.id} \"#{spell.name}\"."
      elsif spell_hint.present?
        "They called the spell \"#{spell_hint}\". Find it with find_spells, or make it new if " \
          "nothing matches."
      else
        "No spell was named: find the one they mean, or make a new one."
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
  # spell becomes a draft of its own in the same session, with its own card,
  # so a request that touches several spells is drafted once by a session that
  # knows every part of it.
  def propose!(draft, args)
    args   = args.to_h.stringify_keys
    action = args["action"].to_s
    return problem("action must be create, update or delete") unless SpellDraft.actions.key?(action)

    spell = nil
    if action != "create"
      spell = draft.user.spells.where(archived_at: nil).find_by(id: args["spell_id"])
      return problem("no active spell of theirs has id #{args["spell_id"].inspect}") if spell.nil?
    end

    draft = target_draft(draft, args, spell)
    return problem("no draft #{args["draft_id"].inspect} in this session") if draft.nil?

    attrs  = fields(args)
    before = spell ? snapshot(spell) : {}
    after  = before.merge(attrs)
    if action == "create"
      return problem("a new spell needs a name and code") if after["name"].blank? || after["code"].blank?
      return problem("they already have a spell named #{after["name"].inspect}") if name_taken?(draft.user, after["name"])
    elsif action == "update"
      attrs = attrs.reject { |key, value| before[key] == value }
      return problem("that's the spell exactly as it is: nothing changes") if attrs.empty?
    else
      attrs = {}
    end

    found = action == "delete" ? { errors: [], warnings: [] } : check(draft, after)
    return { ok: false, errors: found[:errors], warnings: found[:warnings] } if found[:errors].any?

    Card.supersede!(draft) if draft.status_proposed?
    draft.update!(
      status:      :proposed,
      action:      action,
      spell:       spell,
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
  # one already open for the same spell (or the same new spell's name), the
  # session's own draft while it has proposed nothing, or a new one beside it.
  #
  # A named draft already proposed for a different spell isn't this one: taken
  # at its word, a second spell's change replaced the first's card, and
  # approving it wrote to the wrong spell.
  def target_draft(draft, args, spell)
    family = draft.family.order(:id).to_a
    if args["draft_id"].present?
      named = family.find { |each| each.id == args["draft_id"].to_i }
      return named if named.nil? || same_target?(named, spell)
    end

    open = family.reject { |each| each.settled? && each != draft }
    match = (
      if spell
        open.find { |each| each.spell_id == spell.id }
      else
        name = args["name"].to_s.squish.downcase
        open.find { |each| each.action_create? && each.title.squish.downcase == name }
      end
    )
    return match if match
    return draft if draft.proposed_at.nil?

    SpellDraft.create!(
      user:         draft.user,
      conversation: draft.conversation,
      request:      draft.request,
      session_id:   draft.session_id,
      status:       :drafting,
    )
  end

  def same_target?(draft, spell)
    return true if draft.proposed_at.nil?

    spell ? draft.spell_id == spell.id : draft.action_create?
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
      if draft.spell && snapshot(draft.spell.reload) != draft.before.to_h
        raise ArgumentError, "The spell changed since this was drafted. Reply here to have it redrafted."
      end

      require_live!(draft)

      ctx     = Familiar::TalentContext.new(draft.user, conversation: draft.conversation)
      outcome = Familiar::Talents.dispatch(Familiar::Talents[:apply_spell_draft], { draft_id: draft.id }, ctx)
      raise ArgumentError, outcome[:error].to_s unless outcome[:ok]

      draft.update!(
        status:      :applied,
        decided_at:  Time.current,
        activity_id: outcome[:activity_id],
        spell_id:    outcome.dig(:data, :spell_id),
      )
    }
    settled!(draft)
  end

  # Nothing reaches a spell that the deployed Arcana can't run: a spell written
  # against a branch's schema waits for that branch to be deployed.
  def require_live!(draft)
    return if draft.action_delete?

    errors = check(draft, draft.after, live: true)[:errors]
    return if errors.empty?

    if draft.session_schema.present?
      raise ArgumentError, "It uses Arcana its change adds, which isn't deployed yet. Approve it " \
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

  # Puts the spell back the way it was before the approved change.
  def dispel!(draft)
    draft.with_lock {
      raise ArgumentError, "Only an applied change can be dispelled." unless draft.status_applied?

      activity = FamiliarActivity.find_by(id: draft.activity_id, user_id: draft.user_id)
      raise ArgumentError, "There's no record of applying it to dispel." if activity.nil?

      begin
        activity.dispel!
      rescue StandardError => e
        raise ArgumentError, e.message
      end
      draft.update!(status: :dispelled, decided_at: Time.current)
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
    SpellDraftCloseWorker.perform_at(at, draft.id)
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
      Rails.logger.warn("[Scribe] couldn't forget draft #{draft.id}'s session: #{e.message}")
      return SpellDraftCloseWorker.perform_in(1.hour, draft.id)
    end
    draft.family.where(closed_at: nil).update_all(closed_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
  end

  # The draft a message is the card or a note for, or a reply was sent to.
  def replied_to(user, message)
    id = message&.metadata.to_h["spell_draft_id"]
    id.present? ? SpellDraft.find_by(user: user, id: id) : nil
  end

  def sent_to_draft?(message)
    message.outbound? && message.metadata.to_h["spell_draft_id"].present?
  end

  # The spell's columns a draft compares and restores, as plain values.
  def snapshot(spell)
    SpellDraft::FIELDS.index_with { |field| spell.public_send(field) }.transform_values { |value|
      value.is_a?(String) ? value : value.as_json
    }.compact
  end

  def fields(args)
    args.slice(*SpellDraft::FIELDS).filter_map { |key, value|
      next if value.nil?

      [key, SpellDraft::SWITCHES.include?(key) ? ActiveModel::Type::Boolean.new.cast(value) : value.to_s]
    }.to_h
  end

  # Checked against the schema its session drafts with, or against the
  # deployed one when `live` is set.
  def check(draft, after, live: false)
    Check.call(
      draft.user,
      code:       after["code"],
      attunement: after["attunement"],
      prophecy:   after["prophecy"],
      schema:     (draft.session_schema unless live),
    )
  end

  def name_taken?(user, name)
    user.spells.where(archived_at: nil).exists?(["LOWER(name) = ?", name.to_s.downcase.strip])
  end

  def problem(text)
    { ok: false, errors: [text], warnings: [] }
  end
end
