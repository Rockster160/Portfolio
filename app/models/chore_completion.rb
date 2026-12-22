# == Schema Information
#
# Table name: chore_completions
#
#  id                        :bigint           not null, primary key
#  achievement_bonus_pebbles :integer          default(0), not null
#  anonymous                 :boolean          default(FALSE), not null
#  base_pebbles              :integer          default(0), not null
#  completed_at              :datetime         not null
#  day_key                   :date             not null
#  hot_multiplier            :float            default(1.0), not null
#  metadata                  :jsonb            not null
#  note                      :text
#  occurrence_skipped        :boolean          default(FALSE), not null
#  paid_pebbles              :integer          default(0), not null
#  payout_skipped            :boolean          default(FALSE), not null
#  skipped_reason            :text
#  streak_multiplier         :float            default(1.0), not null
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  chore_id                  :bigint           not null
#  client_mutation_id        :string
#  parent_chore_id           :bigint
#  recorded_by_user_id       :bigint
#  user_id                   :bigint           not null
#
class ChoreCompletion < ApplicationRecord
  include Castable, Dispellable

  dispellable label: ->(completion) { completion.chore&.name }

  belongs_to :chore
  belongs_to :user
  # Who pressed the button, when that is somebody other than the person being
  # credited — marking a chore done on a housemate's behalf. NULL whenever the
  # two are the same, which is every ordinary tap, so `recorder` below is the
  # one thing that ever needs asking.
  belongs_to :recorded_by_user, class_name: "User", optional: true
  # `chore_id` is the ACTUAL chore that was tapped. When the tapped chore
  # is a sub-chore, `parent_chore_id` denormalizes `chore.parent_chore_id`
  # so parent-level aggregations (the parent card's "done today across all
  # sub-chores", threshold windows shared across siblings) are a single
  # `WHERE parent_chore_id = X` away instead of a JOIN.
  belongs_to :parent_chore, class_name: "Chore", optional: true

  before_validation :sync_parent_chore_id
  before_validation :drop_redundant_recorder

  # Invoke Arcana on each lifecycle change so users can wire automations
  # against chore completion + undo (e.g. log an ActionEvent, post to
  # SMS, etc.). Pattern mirrors AgendaItem / Spell / ActionEvent.
  after_create_commit  :invoke_created
  after_update_commit  :invoke_updated
  after_destroy_commit :invoke_destroyed
  # A stand-in waiting to hear who did it, undone before anyone answered: the
  # question about it goes with it, wherever the undo came from.
  after_destroy_commit :retract_who_question
  # Every completion moves a chore in or out of the due set, so the "Chores"
  # list has to be redrawn. Deliberately NOT on the Arcana bus like the invocation
  # above: an anonymous completion (and a skip, which is one) invokes nothing
  # at all, and those are exactly the two that take a chore off the list.
  after_commit :sync_chore_list, on: [:create, :update, :destroy]
  # And moves the chore's calendar entry on to its next day, or back.
  after_commit :sync_agenda, on: [:create, :update, :destroy]
  # Note: marked_due_at is NOT cleared here on completion. Same-day
  # mutations would shift the chore's slot in the Today tab, violating
  # the "locked at 4am" contract. ChoreDailyResetWorker clears it at
  # the next chore-day rollover for any chore with a completion that
  # postdates the mark.

  # History search via the app-wide `.query(q)` scope.
  #   notes:test            → notes ILIKE %test%
  #   time>2026-05-01       → completed_at > date
  #   name:Cat              → joined chore.name ILIKE %Cat%
  #   amount>1              → paid_pebbles > 1 (=, !=, <, >, <=, >=)
  #   bare keyword          → matches across notes + chore name
  # `name:` reaches through to the chore, so every search term has to be
  # resolvable with `chores` in scope. Without this the `name:` branch built SQL
  # saying `chores.name ILIKE ...` against a bare `chore_completions` — and
  # `raw_sql` RUNS the fragment to validate it, so it raised UndefinedTable
  # every time. ChoresController#safe_query rescues and returns the unfiltered
  # scope, which is why history search by name quietly returned everything
  # instead of erroring. Left-outer to match LogTracker: `stripped_sql` knows
  # how to strip a LEFT OUTER JOIN off the front of a fragment and does not
  # know how to strip an INNER one.
  def self.search_scope
    left_outer_joins(:chore).references(:chore)
  end

  search_terms :id, :note, :paid_pebbles,
    notes:  :note,
    amount: :paid_pebbles,
    time:   :completed_at,
    is:     :is_search,
    name:   "chores.name"

  scope :for_day, ->(day) { where(day_key: day) }

  # Done by somebody outside the household: it settles the chore so it stops
  # coming up, credits nobody, and pays nothing. `recorder` is whoever marked
  # it, kept as the row's user; display ignores it (see #credited).
  def self.record_anonymous!(chore, recorder, at:, note: nil, tab_id: nil)
    completion = create!(
      chore:          chore,
      user:           recorder,
      completed_at:   at,
      day_key:        ChoreDay.current(recorder, at: at),
      payout_skipped: true,
      skipped_reason: "Marked done by someone outside the household",
      anonymous:      true,
      note:           note.to_s,
    )
    related = (chore.parent_chore if chore.sub_chore?)
    ChoreBroadcaster.broadcast_changes!(recorder, chore, related: related, actor_tab_id: tab_id)
    completion
  end

  # `is:today` — a RELATIVE window, which is the only kind a stored condition
  # can use. `time>2026-08-12` is fine typed into a search box and useless
  # written into a reminder that fires every night, since the date it was
  # authored on is not the date it runs on.
  #
  # Days here are CHORE days, not calendar days: the boundary is the household's
  # reset (see ChoreDay), so a chore ticked off at 1am still counts for the
  # evening it belonged to. `day_key` is stamped at completion from exactly that
  # notion, so this is a plain indexed column compare rather than a clock
  # calculation done twice and hoped to agree.
  #
  # Mirrors AgendaItem#is_search, including returning `none` for a word it
  # doesn't know — a filter that silently matched everything would read as
  # "condition satisfied" and fire the thing it was meant to hold back.
  scope :is_search, ->(val) {
    today = ::ChoreDay.current
    case val.to_s.downcase
    when "today"                then for_day(today)
    when "yesterday"            then for_day(today - 1)
    when "week"                 then where(day_key: (today - 6)..today)
    when "credited"             then credited
    when "anonymous"            then where(anonymous: true)
    when "paid"                 then paid
    when "skipped"              then where(payout_skipped: true)
    else none
    end
  }
  scope :paid, -> { where(payout_skipped: false) }
  # "Credited" = counts as someone's done-by-me action. Anonymous
  # completions still satisfy the schedule + cooldown (the work got
  # done) but are NOT attributed to any household member, so they're
  # excluded from done_count_today, actor display, and streak math.
  scope :credited, -> { where(anonymous: false) }
  # A skipped occurrence. `anonymous` is the wider category — "credited
  # to nobody" — and every uncredited behavior (cooldown held, carryover
  # satisfied, grey ring, no streak, no invocation) already keys on it,
  # so a skip carries it too. This column is the narrower claim: nobody
  # did the thing, and the occurrence was let go on purpose. The two
  # differ only in what they say — an anonymous row means somebody
  # outside the household did it, a skipped one means it didn't happen.
  scope :skipped_occurrences, -> { where(occurrence_skipped: true) }

  # The person who marked it done. Falls back to the credited user, so this
  # is safe to read on any row including every one written before the column
  # existed.
  def recorder = recorded_by_user || user

  def credited_to_other? = recorded_by_user_id.present? && recorded_by_user_id != user_id

  # Snapshot of the fields a spell is most likely to want to read
  # off `chore_completion.*` — the chore name + paid amount + day key
  # + skipped reason. Keeps the invocation payload self-contained so
  # attunements don't have to round-trip to the DB for common fields.
  #
  # `changes` (optional) is a saved_changes-style hash of
  # `{ field => [old, new] }`. Surfaced on :edited so attunements can
  # tell what actually changed (and skip work when their interest
  # didn't move) without re-querying the DB.
  def arcana_attrs(action:, changes: nil)
    base = {
      id:                    id,
      action:                action,
      chore_id:              chore_id,
      chore_name:            chore&.name,
      parent_chore_id:       parent_chore_id,
      parent_chore_name:     parent_chore&.name,
      paid_pebbles:          paid_pebbles,
      payout_skipped:        payout_skipped,
      skipped_reason:        skipped_reason,
      day_key:               day_key&.iso8601,
      completed_at:          completed_at&.iso8601(3),
      completed_by_user_id:  user_id,
      completed_by_username: user&.username,
      # Present on every payload so an attunement can branch on it without
      # having to know whether the key exists. `recorded_by_*` names the
      # person who marked it, which is the same person unless somebody was
      # credited for work they did but did not record.
      recorded_by_user_id:   recorder&.id,
      recorded_by_username:  recorder&.username,
      credited_to_other:     credited_to_other?,
      metadata:              metadata || {},
    }
    base[:changes] = changes if changes.present?
    base
  end

  private

  # An ordinary tap records itself; storing that is a second copy of `user_id`
  # that every reader would then have to compare. NULL is the same person.
  def drop_redundant_recorder
    self.recorded_by_user_id = nil if recorded_by_user_id == user_id
  end

  # Denormalized so sibling / parent-aggregate queries don't need a JOIN.
  # Refreshed on every save — a completion moved to a different chore
  # (History-page reassignment) picks up the new chore's parent.
  def sync_parent_chore_id
    self.parent_chore_id = chore&.parent_chore_id
  end

  def invoke_created
    return if anonymous

    fan_out_invocation(arcana_attrs(action: :completed))
  end

  def invoke_updated
    # No-op when nothing actually changed (Rails can fire after_update_commit
    # on touch-only saves). The invocation payload exposes saved_changes so
    # attunements can compare old vs new and short-circuit idempotently.
    return if saved_changes.blank?
    return if anonymous

    fan_out_invocation(arcana_attrs(action: :edited, changes: saved_changes))
  end

  def invoke_destroyed
    return if anonymous

    fan_out_invocation(arcana_attrs(action: :uncompleted))
  end

  def retract_who_question
    ChoreWhoDidIt.retract!(self)
  end

  # Household-shared chores invoke Arcana for every household
  # member so spells owned by any member run — otherwise a
  # completion by one member silently no-ops another member's
  # automations (e.g. "remove list item on completion"). Personal
  # chores stay scoped to the completing user.
  def fan_out_invocation(attrs)
    payload = with_arcana_attrs(attrs)
    invocation_targets.each do |target|
      ::Arcana.invoke(target, :chore_completion, payload)
    end
  end

  # A personal chore reaches the credited user AND, when they are different,
  # whoever recorded it. That second one is not the household — it is one
  # named person who took an action and whose own automations should answer
  # for it.
  #
  # A personal chore marked done and credited to somebody else sends the
  # invocation to THEM alone - and if they own no RecordLinks, the item sits on the
  # Chores list looking undone. Crediting somebody must not quietly hand your
  # automations to them.
  def invocation_targets
    return [user, recorded_by_user].compact.uniq unless chore.share_household?

    User.where(chore_household_id: chore.chore_household_id).to_a
  end

  def sync_chore_list
    ChoreListSync.enqueue_for_household(chore&.chore_household_id)
  end

  def sync_agenda
    ChoreAgenda.enqueue_if_shown(chore&.chore_household_id)
  end
end
