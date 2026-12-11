module Familiar
  # A correction replaces the thing it corrects.
  #
  # "Add trail mix to Shopping" lands a row; "that was supposed to be under
  # Costco" lands another one. Left alone the thread now shows the same item
  # twice with one of them wrong — and on a level-2 row that's worse than
  # cosmetic, because both rows point at the SAME record: unchecking the stale
  # one to tidy up deletes what the corrected one just filed properly.
  #
  # Identity is the talent's own `merge_key`, which already means "the same thing,
  # asked for again" — it's what collapses duplicates inside a single turn. A
  # talent that declares none gets a fresh random key per call, so it never
  # matches and never replaces anything. That's the right default: retiring
  # someone's pending ask is only safe where the talent has said what makes two
  # calls the same thing.
  module Supersede
    module_function

    PROPOSALS = "familiar_proposals".freeze
    STATUS    = "superseded".freeze

    # A checklist stays tappable for days, but a correction lands within a few
    # exchanges. Bounded so a long thread doesn't rescan its whole history.
    LOOKBACK = 25

    # What a row can be retired FROM. `pending` is an ask nobody answered;
    # `executed` is a level-2 row whose record the new one has just rewritten.
    # Everything else (failed, cancelled, dispelled, already superseded) is history
    # and stays exactly as it is.
    REPLACEABLE = %w[pending executed].freeze

    # ...and all a `supersedes: :pending` talent can retire. Its key names a
    # QUESTION rather than a record, so the replacement writes its own and the
    # earlier one is still there afterwards — a rescheduled interview leaves the
    # first booking's note and its calendar entry standing, and the untick on
    # that row is the only way to take them back. Retiring it would read as
    # tidying up and quietly remove the way back.
    PENDING_ONLY = %w[pending].freeze

    # Retire whatever `action` replaces. `keys` are the merge_keys it just
    # posted; anything earlier in the same conversation carrying one of them is
    # done with.
    def replace!(action:, keys:)
      wanted = Array(keys).map(&:to_s).compact_blank.to_set
      return if wanted.empty? || action.conversation_id.blank?

      rescued = []
      salvage = {}
      recent(action).each { |old|
        queue = retire(old, wanted)
        next if queue.empty?

        rescued.concat(queue)
        # The values that queue was carrying come with it. Without this a
        # corrected form drops the answers collected before it, and the step
        # behind the queue asks for a `{{name}}` that used to exist.
        salvage = Familiar::ProposalBuilder.vars_on(old).merge(salvage)
      }
      return if rescued.empty?

      # A queue rescued off something we just retired belongs behind whatever
      # replaced it, rather than nowhere.
      input = action.talent_input.is_a?(Hash) ? action.talent_input : {}
      action.update!(talent_input: input.merge(
        "deferred" => Array(input["deferred"]) + rescued,
        "vars"     => salvage.merge((input["vars"] || {}).to_h),
      ))
    rescue StandardError => e
      Familiar::Errors.report(section: "supersede.replace", exception: e, user: action&.user)
      nil
    end

    class << self
      private

      def recent(action)
        ConversationAction
          .where(conversation_id: action.conversation_id, talent_name: [PROPOSALS, Familiar::FormAction::TALENT_NAME])
          .where.not(id: action.id)
          .order(created_at: :desc)
          .limit(LOOKBACK)
          .to_a
      end

      # Returns whatever queue was stranded by retiring this one.
      def retire(action, wanted)
        rescued = []
        touched = false

        action.with_lock do
          action.reload
          touched = form?(action) ? retire_form?(action, wanted) : retire_rows(action, wanted)
          next unless touched

          # Nothing is left to answer here, so anything queued behind it was
          # waiting on a tap that will never come. Hand it back.
          if action.pending? && settled?(action)
            rescued.concat(Familiar::ProposalBuilder.claim_deferred(action))
            action.state      = :decided
            action.decided_at = Time.current
          end
          action.save!
        end

        rerender(action) if touched
        rescued
      end

      def retire_rows(action, wanted)
        buttons = Array(action.buttons).map(&:deep_dup)
        hit = false
        buttons.each { |btn|
          next unless wanted.include?(btn["merge_key"].to_s)
          next unless replaceable(btn).include?(btn["status"].to_s)

          # Kept so the row can still render as "this DID run, and then got
          # replaced" rather than flattening into "never happened".
          btn["superseded_from"] = btn["status"]
          btn["status"]          = STATUS
          # On an executed row the replacement owns that record now, and
          # dispelling this one would delete it. On a pending row there is
          # nothing to dispel.
          btn["dispellable"] = false
          hit = true
        }
        action.buttons = buttons if hit
        hit
      end

      # Which states THIS row can be retired from, which is the talent's call: an
      # executed row is only replaceable where the new call owns what the old
      # one wrote. An unknown talent keeps the old behavior rather than widening
      # or narrowing on a guess.
      def replaceable(btn)
        talent = Familiar::Talents[btn["talent_name"]].to_h
        talent[:supersedes] == :pending ? PENDING_ONLY : REPLACEABLE
      end

      # Nothing to rewrite on a form — retiring one is entirely the state change
      # in `retire`, so this only answers whether it's the right form.
      def retire_form?(action, wanted)
        return false unless action.pending?

        wanted.include?(action.talent_input["merge_key"].to_s)
      end

      def settled?(action)
        return true if form?(action)

        Array(action.buttons).none? { |b| b["status"].to_s == "pending" }
      end

      def form?(action)
        action.talent_name == Familiar::FormAction::TALENT_NAME
      end

      def rerender(action)
        message = action.message
        return if message.nil?

        meta = (message.metadata || {}).merge("action_state" => action.decided? ? "decided" : "pending")
        meta = if form?(action)
          meta.merge("form" => (meta["form"] || {}).merge("status" => STATUS))
        else
          meta.merge("buttons" => action.buttons)
        end
        message.update!(metadata: meta)
        broadcast(action.user, message.reload)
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
