module Familiar
  # Everything one person's companion holds about them, searched.
  #
  # This is the retrieval half of retiring `LORE_RECALL_LIMIT`. The old design
  # injected the 30 highest-priority lore entries into every prompt and reached
  # nothing else; anything past the cap was simply unreachable, and because the
  # ordering was by reinforcement count, the first rows dropped were the ones
  # mentioned once and never repeated. "We forgot the sleeping bags" is exactly
  # that shape: said once, useless for months, and the whole point of keeping it.
  #
  # So recall is now: preferences ship inline (see
  # Familiar::Personality#lore_block), and everything else is found here — by
  # tag when the conversation names a subject, by text when the person is
  # groping for a half-remembered thing.
  #
  # Text matching covers the content, the summary AND every note, because on a
  # thread added to five times the searchable words are usually in the notes
  # rather than the sentence that started it.
  module LoreSearch
    module_function

    LIMIT = 12

    # `kinds` narrows to particular record types — the stash talents pass
    # `[:stash]` so "what am I holding" can't start returning preferences.
    # `status: :live` for still-open only, `:all` for everything including
    # finished and dropped. Default is everything: someone asking about an old
    # thought rarely remembers whether they ever closed it.
    def call(user:, query: nil, tags: nil, kinds: nil, status: :all, limit: LIMIT, threads_only: false)
      scope = Lore.where(user_id: user.id)
      scope = scope.where(kind: Array(kinds).map { |k| Lore.kinds[k.to_s] }.compact) if kinds.present?
      scope = scope.live if status.to_sym == :live
      scope = matching(scope, query)
      scope = tagged(scope, tags)
      scope = scope.where(id: LoreNote.select(:lore_id)) if threads_only

      ordered = scope.order(Arel.sql("severity DESC, COALESCE(last_touched_at, created_at) DESC"))
      { lore: ordered.limit(limit).includes(:notes).to_a, total: scope.unscope(:order).count }
    end

    # A plain OR across the content, the summary and the notes. Deliberately not
    # the tokenizing query syntax the events search uses: a lore entry has no fields
    # worth addressing individually, and every term someone would search for is
    # somewhere in the prose.
    #
    # Every word first. A query written as a bag of words - "Gulliver rescued
    # count logged" - rarely has all of them in one row, so when nothing holds
    # every word, any word will do, and the rows holding the most come first.
    def matching(scope, query)
      words = query.to_s.split(/\s+/).map(&:strip).compact_blank
      return scope if words.empty?

      every = words.reduce(scope) { |acc, word| acc.where(HOLDS_WORD, q: like(word)) }
      return every if every.exists?

      held = words.select { |word| word.length >= 3 }.map { |word|
        Lore.sanitize_sql_array([HOLDS_WORD, { q: like(word) }])
      }
      return every if held.empty?

      scope.where(held.map { |sql| "(#{sql})" }.join(" OR ")).order(
        Arel.sql("#{held.map { |sql| "(CASE WHEN #{sql} THEN 1 ELSE 0 END)" }.join(" + ")} DESC"),
      )
    end

    HOLDS_WORD = "lore.content ILIKE :q OR lore.summary ILIKE :q OR " \
                 "lore.id IN (SELECT lore_id FROM lore_notes WHERE body ILIKE :q)"

    def like(word)
      "%#{sanitize_like(word)}%"
    end

    # Tag containment, OR across the terms — someone asking about camping wants
    # anything touching camping, not the intersection of every word they said.
    #
    # `category` is matched by the same terms. It is a separate column for the
    # stash pile's sake, and a caller searching "work" should not have to know
    # which of the two holds the word.
    def tagged(scope, tags)
      terms = Array(tags).map { |t| t.to_s.downcase.strip }.reject(&:empty?).uniq
      return scope if terms.empty?

      cats = terms.filter_map { |t| Lore.categories[t] }
      sql  = terms.map { "lore.tags @> ?" }
      args = terms.map { |t| [t].to_json }
      if cats.any?
        sql << "lore.category IN (?)"
        args << cats
      end
      scope.where(sql.join(" OR "), *args)
    end

    def sanitize_like(word)
      word.gsub(/[\\%_]/) { |c| "\\#{c}" }
    end

    # One line per hit, id first because every talent that acts on one takes it. A
    # thread reports how much is in it and the newest thing said, since that is
    # nearly always more use than the seed for telling threads apart.
    def rows(entries, now=Time.current)
      entries.map { |lore| row(lore, now) }
    end

    # A summary is a label and carries none of the facts - "Gulliver count" has
    # no count in it - so the content always follows it, given the room a whole
    # sentence needs.
    def row(lore, now=Time.current)
      bits = ["##{lore.id}"]
      bits << "#{lore.summary.strip}:" if lore.summary.present?
      bits << lore.content.to_s.strip.truncate(160)
      bits << "(#{labels(lore, now).join(", ")})"
      latest = lore.notes.last
      bits << "— latest: #{latest.body.to_s.strip.truncate(70)}" if latest
      bits.join(" ")
    end

    def labels(lore, now)
      out = [lore.kind]
      out << lore.category_label.downcase if lore.category.present?
      out << lore.status unless lore.status_active?
      out.concat(lore.tag_list)
      out << (lore.thread_label(now) || "held #{lore.waiting_label(now)}")
      out
    end
  end
end
