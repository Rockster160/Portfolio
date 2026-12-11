module Familiar
  # Rough token estimate of a Familiar conversation's HISTORY, used only to decide
  # when to compact. Exact tokenizer output isn't needed - a coarse char/4
  # heuristic on message bodies is enough to hit the thresholds reliably.
  #
  # Deliberately history-ONLY. The system prompt and tool schemas are a large
  # fixed cost (see FIXED_OVERHEAD) that compaction cannot reduce, so folding
  # them into the number being thresholded would mean every conversation looks
  # near-limit from its first message. History is the only thing compaction
  # shrinks, so history is what we measure. Familiar::Compactor compares this
  # against the window left over after the fixed cost.
  #
  # Post-compact the history is just the messages after `familiar_recap_at` plus
  # the recap, so the same estimator naturally shrinks after a rotation.
  module TokenEstimator
    module_function

    CHARS_PER_TOKEN      = 4
    PER_MESSAGE_OVERHEAD = 20   # role tags, framing tokens
    # An `input_image`, once OpenAI tiles it. Rough, but bodies alone would say
    # a photo costs nothing — the one case where char/4 is not merely coarse but
    # blind. Only the NEWEST message counts: History sends an image's pixels once
    # on the turn it arrives, and every replay after that is just its filename.
    IMAGE_TOKENS = 1_100

    # Fixed per-turn cost of everything that is not conversation history.
    # Measured 2026-08-05 with the byte theme:
    #
    #   prompt total      ~25,206   (Personality.for, byte theme, all features)
    #   registry schemas  ~18,422   (Talents.function_schemas, 46 talents)
    #   Turn's own tools   ~2,210   (see below)
    #   ===========================
    #   TOTAL             ~45,838
    #
    # The schema half was reading ~2,200 LOW because the recipe below used to
    # measure `Familiar::Talents.function_schemas` alone. That's the registry, which
    # is most of the list but not the list: get_context, read_summons,
    # view_image, read_attunement_guide and the five side effects are assembled
    # separately in Familiar::Oracle::Turn#tools and ship on every turn too.
    #
    # The roster IS counted even though it's per-person, because everyone who
    # actually uses this is in a household, so it ships every turn for all of
    # them. Not counted, because these genuinely start at zero: durable
    # lore, this thread's notes, and the held-items block.
    #
    # Re-measure if the rules, tone profile, or talent count change materially —
    # against a user who has every feature, since the schemas are gated. Take
    # the tool array from Turn#tools rather than the registry:
    #   Familiar::Personality.for(user, conversation: c).bytesize / 4
    #   JSON.generate(turn.tools).bytesize / 4
    FIXED_OVERHEAD = 45_838

    def estimate_for(conversation)
      compact_at  = compact_timestamp(conversation)
      scope       = conversation.messages
      scope       = scope.where("created_at > ?", compact_at) if compact_at
      body_tokens = scope.pluck(:body, :metadata).sum { |body, meta| body_cost(sent_body(body, meta)) }
      body_tokens + image_cost(scope) + recap_cost(conversation)
    end

    # What actually goes over the wire for a row, which is not always what's
    # stored. A seed - tapped or fired - is replayed as a short stand-in rather
    # than its several KB of instructions (see Familiar::Oracle::History), so counting
    # the stored body would have a thread with a week of briefings and a day of
    # job mail in it looking tens of thousands of tokens heavier than the turn
    # it's describing - and compacting that much sooner than it needs to. The
    # body goes in because the fired ones are stood in by SIZE.
    def sent_body(body, metadata)
      Familiar::Oracle::History.seed_standin(metadata, body) || body
    end

    def image_cost(scope)
      newest = scope.order(created_at: :desc).limit(1)
      count  = ActiveStorage::Attachment.where(
        record_type: "Message", name: :files, record_id: newest.select(:id),
      ).count

      count * IMAGE_TOKENS
    end

    def body_cost(body)
      return 0 if body.blank?

      (body.length / CHARS_PER_TOKEN) + PER_MESSAGE_OVERHEAD
    end

    def compact_timestamp(conversation)
      ts = conversation.metadata["familiar_recap_at"] if conversation.metadata.is_a?(Hash)
      return nil if ts.blank?

      Time.zone.parse(ts.to_s)
    rescue StandardError
      nil
    end

    def recap_cost(conversation)
      recap = conversation.metadata["familiar_recap"] if conversation.metadata.is_a?(Hash)
      body_cost(recap)
    end
  end
end
