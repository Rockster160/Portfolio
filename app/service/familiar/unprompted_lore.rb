module Familiar
  # A briefing naming back one of the heavy things they're carrying.
  #
  # A morning briefing can close with "And I'm holding that <X> note for you
  # too, so you don't have to keep it in your head". The record is real - theirs,
  # in their own words - but the seed carried no section about it at all. It
  # came from `situation_block`, which rides in every prompt.
  #
  # That block's instruction is bolded and could not be plainer:
  #
  #   **Do not name it back at them unprompted.** Bringing it up is theirs to
  #   do. Saying the hard thing out loud to prove you remembered can land as
  #   picking at a bruise, and they cannot un-hear it.
  #
  # This is that failure in the exact form the paragraph describes: announcing
  # that it is being held, to prove it is being held, when nothing was asked.
  #
  # ## Why a briefing is the one place this is checkable
  #
  # Everywhere else, naming a carried thing can be right - they raised it, and
  # following their lead is the whole rule. A briefing has no "they": the seed
  # is the input and the seed decides the subject, so anything about a carried
  # lore arrived unprompted by definition.
  #
  # ## Why the facts are subtracted
  #
  # Lore about somebody's surgery and an agenda item for that surgery share
  # their words. If the seed carried it, the briefing is ALLOWED to say it -
  # that is the seed doing its job. So only the words that are in the lore and
  # NOT in the facts can convict a sentence, which makes "the seed decides the
  # subject" the literal test rather than a paraphrase of one.
  module UnpromptedLore
    module_function

    # Grammar is not a subject, and at the one-word bar a grammar word is a
    # veto on any sentence containing it.
    #
    # `Flourish::FILLER` is tuned for a different question - whether a trailing
    # clause carries a FACT - and it keeps "that", "there", "then", "when" and
    # "will", all of which are four letters and survive the length test. Eve's
    # fridge note reads "leftover food in my fridge THAT needs to be eaten", so
    # `that` went into the pool, and over her last 20 briefings it convicted two
    # sentences that have nothing to do with the note: "Check the front flower
    # bed at 7pm today, that one's on deck" and "Rain is due on Tuesday, so
    # that's the bit worth keeping one eye on!". With these out, the same corpus
    # cuts one sentence and it is the one this module is for.
    #
    # `Restatement::FILLER` is the list already written for exactly this - "stop
    # grammar from counting as agreement" - so it is reused rather than copied.
    # It can only ever REMOVE a veto, so no sentence starts being cut because
    # of it.
    #
    # The prepositions on top are the same kind of word. At the one-word bar, a
    # carried lore with "about" or "before" in it would cut every sentence
    # saying how long something has waited or what to finish first.
    GRAMMAR = (Familiar::Restatement::FILLER | %w[about after before since until while]).freeze

    BACK_REFERENCE = /\A(?:that one|that|it)\b/i

    # `seed` is the request the briefing answered, for the one piece of news it
    # words itself instead of carrying in the facts (see `seed_news`).
    def trim(body, lore, facts, seed: nil)
      text = body.to_s
      return text if text.blank?

      rows = Array(lore)
      known = "#{facts} #{seed_news(seed)}"
      # Two pools, two bars, and two different things being counted: a carried
      # lore convicts on one word out of all of them together, a preference on
      # two words out of ONE note. See `names?` and `loose_word_sets`.
      light, heavy = rows.partition { |lore| lore.respond_to?(:kind_preference?) && lore.kind_preference? }
      private_words = distinctive(heavy, known)
      loose_sets    = loose_word_sets(light, known)
      return text if private_words.empty? && loose_sets.empty?

      kept = []
      dropped = false
      # Same split and the same separator handling as Familiar::DayClaim and
      # `without_empty_chore_note`: the break that led INTO a dropped sentence
      # leaves with it.
      text.split(/((?<=[.!?])\s+)/).each { |part|
        next kept << part if part.blank?

        # A sentence pointing back at the one just cut goes with it - otherwise
        # "That one's been sitting for 9 weeks" lands on whatever was said
        # before it. Only inside the same paragraph: a blank line starts a new
        # beat, and "It's snowing today" opening one is about the weather.
        orphaned = dropped && !kept.last.to_s.include?("\n\n") && part.match?(BACK_REFERENCE)
        dropped = !seed_item?(part, facts) && (
          orphaned ||
          names?(part, private_words, at_least: 1) ||
          loose_sets.any? { |words| names?(part, words, at_least: 2) }
        )
        if dropped
          Rails.logger.info("[Familiar::UnpromptedLore] dropped a sentence naming a prompt-resident lore")
          kept.pop
        else
          kept << part
        end
      }

      out = kept.join.strip
      # Never hand back less than a sentence, same as the repairs either side.
      out.match?(/[a-z]/i) ? out : text
    rescue StandardError => e
      Rails.logger.warn("[Familiar::UnpromptedLore] trim failed: #{e.class}: #{e.message}")
      body.to_s
    end

    # A clear day reaches the seed as a sentence of its own rather than as a
    # fact, so without this its words were the lore's alone: "Your day is
    # clear" was cut for sharing `clear` with a held-back thought, and the
    # line left after the greeting pointed at nothing.
    def seed_news(seed)
      line = Familiar::TodayBriefing::DAY_IS_CLEAR
      seed.to_s.include?(line) ? line : ""
    end

    # The words that belong to a carried lore and to nothing the seed said.
    #
    # NOT logged, and never returned anywhere they could be written down: these
    # are the contents of the heaviest things somebody has said, and this module
    # exists to keep them out of a message.
    def distinctive(lore, facts)
      said = Familiar::Flourish.significant(facts.to_s).to_set
      Array(lore).flat_map { |lore|
        Familiar::Flourish.significant(lore.content.to_s)
      }.uniq.reject { |word| said.include?(word) || word.length < 4 || GRAMMAR.include?(word) }
    end

    # Each preference's own words, ONE LIST PER NOTE rather than all of them
    # poured into a single bag.
    #
    # The bar was two words and the bag was every preference at once, so two
    # words out of two DIFFERENT notes convicted a sentence - and against
    # twenty-odd live preferences almost any warm sentence clears that. A
    # briefing lost the only line on it that way: the float sentence said a
    # two-week-old thought was still `sitting` there and invited her to get
    # `back` to it, and those two words came from two unrelated notes, one about
    # a pile of thoughts and one about being distracted.
    #
    # `names?`'s own comment has always described a per-note rule - "the
    # preferences worth guarding are whole phrases and land several of their
    # words in one sentence". This is the code catching up with it.
    #
    # A word that two different notes BOTH use is dropped as well, on the same
    # ground the facts are subtracted on: vocabulary two notes share is ordinary
    # vocabulary, and belongs to neither of them.
    def loose_word_sets(lore, facts)
      lists  = Array(lore).map { |lore| distinctive([lore], facts) }
      shared = lists.flatten.tally.filter_map { |word, count| word if count > 1 }.to_set
      lists.map { |words| words.reject { |word| shared.include?(word) } }.reject(&:empty?)
    end

    # A sentence naming one of the seed's own agenda items is the seed's, so no
    # lore can convict it. The one word that tips a sentence is often its
    # lead-in rather than its subject - "After that, 8pm is Game Night!" went
    # for "after" - and cutting it takes an appointment out of the briefing.
    #
    # A stashed thought the seed handed over is the same: ON THEIR MIND asks
    # for it by name, so the sentence floating it is doing what it was told,
    # whatever a preference note shares with the words around it.
    #
    # So is a chore the seed listed under JOBS TODAY.
    def seed_item?(part, facts)
      return false unless facts.is_a?(::Hash)

      Familiar::SeedItem.any_named_in?(part, facts) ||
        seed_stash_named?(part, facts) ||
        seed_job_named?(part, facts)
    end

    # A chore reaches a sentence conjugated and reordered - "Refill Kitty Food"
    # comes back as "Kitty food needs a refill" - so it is matched on words
    # rather than the title: half of its name's own, or its group, which is
    # what a summarized day says instead ("it's trash day").
    def seed_job_named?(part, facts)
      words = Familiar::Flourish.significant(part).to_set
      Array(facts[:jobs]).any? { |job|
        next false unless job.is_a?(::Hash)

        name = Familiar::Flourish.significant(job[:name]).select { |word| word.length >= 4 }
        Familiar::Flourish.significant(job[:group]).any? { |word| words.include?(word) } ||
          (name.any? && name.count { |word| words.include?(word) } * 2 >= name.length)
      }
    end

    def seed_stash_named?(part, facts)
      text = part.downcase
      Array(facts[:stash]).any? { |idea|
        title = (idea[:idea] if idea.is_a?(::Hash)).to_s.strip.downcase
        title.length >= 2 && text.include?(title)
      }
    end

    # One distinctive word is enough for a carried lore, and that is
    # deliberate. A briefing has no reason to reach for a word that is in one of
    # those and in nothing it was handed; the cost of dropping a sentence is a
    # shorter briefing, and the cost of keeping one is the thing the bolded rule
    # is about.
    #
    # A PREFERENCE takes two, because its vocabulary is the briefing's
    # vocabulary. A note reading "my list means the Ongoing TO DO list"
    # contributes `list`, and at a one-word bar that convicts every sentence
    # about a list - while the preferences worth guarding are whole phrases and
    # land several of their words in one sentence. Two words of the SAME note,
    # which is what `loose_word_sets` exists to ask.
    def names?(part, private_words, at_least: 1)
      return false if private_words.empty?

      words = Familiar::Flourish.significant(part).to_set
      private_words.count { |word| words.include?(word) } >= at_least
    end
  end
end
