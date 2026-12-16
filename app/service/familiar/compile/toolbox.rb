module Familiar
  module Compile
    # What the background lore pass can DO.
    #
    # Compile used to answer in one shot with a JSON blob that Rails applied,
    # which is why it could only ever add: it saw forty labels, wrote what it
    # thought was new, and had no way to look further or fix what was there.
    # These are its hands.
    #
    # Deliberately NOT registered in Familiar::Talents. That registry is the
    # conversational turn's, where every entry becomes a proposal row with a
    # checkbox in front of somebody. Nothing here is ever shown to anyone —
    # this pass runs an hour after the conversation ended and answers to no
    # message.
    class Toolbox
      # Lore outlives the day it was written on, so a word that means a
      # different day tomorrow does not belong in it.
      #
      # A lore row reading "she has an appointment tomorrow at 10:00 AM", with a
      # `check_in_at` on the following evening and no expiry, reads itself out
      # when "tomorrow" means a different day and the appointment has already
      # happened. Other rows
      # carry the same defect ("...tomorrow, since it will be trash day",
      # "...to tonight's agenda"); both have since been dropped, and the third
      # occurrence in three weeks is what says prose is the wrong place for it.
      #
      # "Stands alone" was already there and is evidently not enough - a
      # sentence with "tomorrow" in it reads as standing alone, right up until
      # it is read on a different day. So the failures get named.
      LORE_CONTENT_DATES = "Write every date and time ABSOLUTELY - the weekday, day, " \
                             "month and clock time, as a calendar shows them - never " \
                             "\"tomorrow\", \"tonight\", \"next week\" or \"today\". " \
                             "This row will be read on a day that is not this one.".freeze
      LORE_CONTENT = "The whole fact, as one sentence that stands alone. #{LORE_CONTENT_DATES}".freeze

      # The row is the THING - the idea, the fact - and `kind` and `status`
      # already hold where it stands. Dispel a card by accident and ask whether
      # the idea is still on the pile, and this pass rewrites the row to say so
      # - carrying that moment's confusion along with the idea everywhere it is
      # read.
      REVISED_CONTENT = "The whole row, rewritten: the idea or fact itself and nothing about its " \
                        "standing, which its kind and status already record. " \
                        "#{LORE_CONTENT_DATES}".freeze

      # What this run changed, so the caller can replan check-ins over the
      # result and report what it did.
      attr_reader :written, :touched

      def initialize(user:, conversation:, messages:, now: Time.current)
        @user         = user
        @conversation = conversation
        @messages     = messages
        @now          = now
        @written      = []
        @touched      = []
      end

      # Room to actually go looking. Reading back through a long thread costs a
      # round per page, so a ceiling tight enough to be safe for a turn would
      # spend the whole budget on lookups and leave none for the writing. This
      # is a cheap model against a bounded transcript with nobody waiting on it,
      # and the failure mode of a loop that will not settle is a quiet bill
      # rather than a visible hang.
      MAX_ROUNDS = 14

      SCHEMAS = [
        {
          type:        :function,
          name:        "search_lore",
          strict:      false,
          description: "Search everything held about this person, well past the forty shown to " \
                       "you. Use before writing anything you suspect is already held, and to " \
                       "find the rows a new fact belongs with.",
          parameters:  {
            type:       :object,
            properties: {
              query: { type: :string, description: "Words to match in content, summaries and notes" },
              kind:  { type: :string, enum: %w[concept preference stash followup], description: "Narrow to one kind" },
            },
            required:   [],
          },
        },
        {
          type:        :function,
          name:        "read_conversation",
          strict:      false,
          description: "Read further back in this conversation than the stretch you were given. " \
                       "Use when something refers to an exchange you can't see, rather than " \
                       "guessing what it meant. Answers with ids and times, and you can call it " \
                       "again and again - pass `before` the oldest id you got to keep going back " \
                       "until you have what you need or reach the start.",
          parameters:  {
            type:       :object,
            properties: {
              query:  { type: :string, description: "Words to find. Omit for simply the messages before the stretch." },
              before: { type: :integer, description: "Only messages older than this id" },
            },
            required:   [],
          },
        },
        {
          type:        :function,
          name:        "write_lore",
          strict:      false,
          description: "Hold something new. Only for something not already held - search first.",
          parameters:  {
            type:       :object,
            properties: {
              kind:          { type: :string, enum: %w[concept preference followup] },
              content:       { type: :string, description: LORE_CONTENT },
              summary:       { type: :string, description: "Three to six words" },
              severity:      { type: :integer, description: "0-100" },
              tags:          { type: :array, items: { type: :string } },
              check_in_days: { type: :integer, description: "Days until you'd ask THEM about it, unprompted. The heavier it is the SOONER - what dominates a life right now is 1 or 2, never the date it happens. Omit for none." },
              relevant_days: { type: :integer, description: "Days until the thing it is about has happened. A date in the future goes HERE and never in check_in_days; nothing asks before it. Omit for now." },
              expires_days:  { type: :integer, description: "Days until it stops being true. Omit for a lasting fact." },
            },
            required:   %w[kind content],
          },
        },
        {
          type:        :function,
          name:        "revise_lore",
          strict:      false,
          description: "Rewrite a row that is already held: a fact said better, one that only " \
                       "made sense beside another, one that has drifted. The wording it replaces " \
                       "is kept on the row's thread.",
          parameters:  {
            type:       :object,
            properties: {
              id:       { type: :integer },
              content:  { type: :string, description: REVISED_CONTENT },
              summary:  { type: :string },
              tags:     { type: :array, items: { type: :string } },
              severity: { type: :integer },
              note:     { type: :string, description: "Why, one sentence" },
            },
            required:   %w[id content],
          },
        },
        {
          type:        :function,
          name:        "close_lore",
          strict:      false,
          description: "Retire a row. `done` for something that happened or was resolved, " \
                       "`dropped` for something that stopped being worth holding - including " \
                       "the redundant half of two rows saying one thing. Not for anything on " \
                       "their stash pile - that is theirs to close. `revise_lore` is what a " \
                       "pile row takes.",
          parameters:  {
            type:       :object,
            properties: {
              id:     { type: :integer },
              status: { type: :string, enum: %w[done dropped] },
              note:   { type: :string, description: "Why, one sentence" },
            },
            required:   %w[id status],
          },
        },
        {
          type:        :function,
          name:        "set_check_in",
          strict:      false,
          description: "Arm, move or clear when a follow-up is worth asking about. Pass no days " \
                       "to stop asking. Moving one CLOSER is as much a use of this as pushing it " \
                       "back: news that made something sooner, heavier or realer belongs here as " \
                       "fewer days.",
          parameters:  {
            type:       :object,
            properties: {
              id:            { type: :integer },
              days:          { type: :integer, description: "Days from now until you'd ask THEM about it. Omit to clear." },
              # Without this, "her surgery moved to October" had nowhere to go:
              # `days` is bounded by Lore::CHECK_IN_HORIZON for anything
              # heavy, so a distance put there gets pulled back in. The distance
              # to an EVENT belongs on this field, which the horizon cannot
              # reach — the same split write_lore already has.
              relevant_days: { type: :integer, description: "Days until the thing it is about has happened. Nothing asks before this. Use it for a date, never `days`." },
              # The only one of the note-taking arguments that had no
              # description, and the only one that has landed on the wrong row.
              note:          { type: :string, description: "Why you're asking again about THIS one, one sentence. It is filed on that row and read back with it, so it has to be about that thing and nothing else." },
            },
            required:   %w[id],
          },
        },
        {
          type:        :function,
          name:        "watch_for",
          strict:      false,
          description: "Have a follow-up watch for the chore being marked done, or the event " \
                       "being logged, that would settle it - you get another look at the row " \
                       "when it happens, to close or update it. For a row the chore or event " \
                       "plainly answers (a vet visit and the \"Vet\" event), not one it only " \
                       "relates to. Calling it again replaces the watch; with no `when`, it " \
                       "stops watching.",
          parameters:  {
            type:       :object,
            properties: {
              id:     { type: :integer },
              when:   {
                type:        :string,
                enum:        Familiar::LoreWatch::CONDITIONS,
                description: "chore: marked done. event: logged.",
              },
              target: { type: :string, description: "The chore or event name, as they have it" },
            },
            required:   %w[id],
          },
        },
      ].freeze

      def self.schemas = SCHEMAS

      # Runs one call and answers the model. Every answer is a plain sentence
      # rather than a payload: this model's whole job is judgement about prose,
      # and a row it just wrote reads back more usefully as words.
      def call(name, args)
        args = args.is_a?(Hash) ? args.stringify_keys : {}

        case name.to_s
        when "search_lore"       then search_lore(args)
        when "read_conversation" then read_conversation(args)
        when "write_lore"        then write_lore(args)
        when "revise_lore"       then revise_lore(args)
        when "close_lore"        then close_lore(args)
        when "set_check_in"      then set_check_in(args)
        when "watch_for"         then watch_for(args)
        else "no such tool"
        end
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Compile::Toolbox] #{name} failed: #{e.class}: #{e.message}")
        "that failed: #{e.message}"
      end

      LIMIT = 25

      def search_lore(args)
        scope = Lore.where(user: @user).unexpired
        scope = scope.where(kind: args["kind"]) if Lore.kinds.key?(args["kind"].to_s)
        scope = Familiar::LoreSearch.matching(scope, args["query"]) if args["query"].to_s.strip.present?
        rows  = scope.for_recall.limit(LIMIT).to_a
        return "nothing held matching that" if rows.empty?

        rows.map { |m| line(m) }.join("\n")
      end

      def line(lore)
        bits = ["##{lore.id}", "[#{lore.kind}]"]
        bits << "sev #{lore.severity}" if lore.severity.to_i.positive?
        bits << lore.status unless lore.status_active?
        bits << lore.content.to_s.squish.truncate(220)
        bits << "(tags: #{lore.tag_list.join(", ")})" if lore.tag_list.any?
        bits << Familiar::LoreWatch.suffix(lore).strip if Familiar::LoreWatch.watch_of(lore)
        bits << Familiar::Compile::REWRITTEN if Familiar::Compile.rewritten_since?(lore, @messages.first&.created_at)
        "- #{bits.join(" ")}"
      end

      # Older than the stretch, not a second copy of it: the stretch is already
      # in front of the model, and handing it back doubles the prompt for
      # nothing.
      def read_conversation(args)
        oldest = args["before"].presence || @messages.first&.id
        scope  = @conversation.messages.order(created_at: :desc)
        scope  = scope.where(messages: { id: ...oldest }) if oldest
        words  = args["query"].to_s.split(/\s+/).compact_blank
        scope  = words.reduce(scope) { |acc, word|
          acc.where("messages.body ILIKE ?", "%#{Familiar::LoreSearch.sanitize_like(word)}%")
        }

        rows = scope.limit(LIMIT).to_a.reject { |m| Familiar::Compile.skip?(m) }.reverse
        return "nothing further back - that is the start of the thread" if rows.empty?

        name = @conversation.familiar_name
        zone = Familiar::Day.zone(@user)
        # Ids and times on every line, because without them this can only ever
        # be called once: the model has nothing to pass as `before` and no way
        # to tell how old what it got is.
        lines = rows.map { |m|
          who   = m.direction == "outbound" ? "Them" : name
          stamp = m.created_at.in_time_zone(zone).strftime("%a %-d %b, %-l:%M%P")
          "##{m.id} [#{stamp}] #{who}: #{m.body.to_s.squish.truncate(300)}"
        }
        "#{lines.join("\n")}\n\n(call again with before: #{rows.first.id} for what came before this)"
      end

      # The three kinds this pass may write. `stash` is deliberately absent, and
      # always has been - the schema above has never offered it. What was
      # missing is the enforcement: `Lore.kinds` knows `stash`, so the
      # fallback below waved it through, and rows 91, 97 and 99 all reached the
      # person's pile that way inside two hours. The pile grows when THEY put
      # something on it (`stash_idea`, or the armed latch), in front of them.
      WRITABLE_KINDS = %w[concept preference followup].freeze

      def write_lore(args)
        content = args["content"].to_s.strip
        kind    = args["kind"].to_s
        return "nothing to write" if content.empty?

        if kind == "stash"
          return "the pile is theirs to add to, so that one isn't yours to write - if it is " \
                 "something TRUE ABOUT THEM rather than a job they mean to get to, hold it as " \
                 "a concept or a preference instead."
        end

        return "already held, near enough - revise it instead" if Familiar::Compile.duplicate?(@user, content)

        lore = Lore.new(
          user:           @user,
          source_message: Familiar::Compile.origin_message(@messages, content),
          relevant_at:    Familiar::Compile.days_from(args["relevant_days"], @now),
          kind:           WRITABLE_KINDS.include?(kind) ? kind : "concept",
          content:        content.first(Lore::MAX_CONTENT),
          summary:        args["summary"].to_s.strip.presence&.first(Lore::MAX_SUMMARY),
          severity:       Familiar::Compile.clamp_severity(args["severity"]),
          expires_at:     Familiar::Compile.days_from(args["expires_days"], @now),
          last_used_at:   @now,
        )
        lore.tag_list = args["tags"] if args["tags"].present?
        arm(lore, args["check_in_days"])
        arm_after_date(lore) if lore.check_in_at.nil?
        lore.save!
        @written << lore

        "held as ##{lore.id}"
      end

      def revise_lore(args)
        lore  = find!(args)
        content = args["content"].to_s.strip
        return "nothing to write" if content.empty?
        return "unchanged" if content == lore.content

        # The row is what everything reads, so the version it replaced has to
        # survive somewhere or a bad rewrite is invisible.
        lore.notes.create!(body: "Was: #{lore.content.to_s.truncate(400)}", source: :companion)
        lore.notes.create!(body: args["note"].to_s.strip, source: :companion) if args["note"].to_s.strip.present?
        lore.content  = content.first(Lore::MAX_CONTENT)
        lore.summary  = args["summary"].to_s.strip.presence&.first(Lore::MAX_SUMMARY) if args.key?("summary")
        lore.severity = Familiar::Compile.clamp_severity(args["severity"]) if args.key?("severity")
        lore.tag_list = args["tags"] if args["tags"].present?
        lore.save!
        @touched << lore

        "##{lore.id} rewritten"
      end

      # THE PILE IS NOT YOURS TO CLEAR.
      #
      # `kind: stash` is the person's own list of things they mean to get to,
      # and it changes when THEY say so - `finish_idea`, `drop_idea`,
      # `move_idea`, each of them a talent called in front of them, each leaving a
      # card they can dispel. A compile pass reading a transcript half an hour
      # later is not that, and it leaves no card and no receipt.
      #
      # Lore 95 ("Alexa fan and blind commands") went `dropped` at 12:54 with
      # nothing in the thread at 12:54 about it and no `conversation_actions` row. The
      # person had asked 34 minutes earlier to ADD to that entry - the opposite
      # of finishing with it - and ended the day with it gone off the pile and
      # nothing anywhere saying it had happened.
      #
      # Familiar::SideEffects#apply_forget already draws this exact line for the
      # same reason, in almost the same words.
      def close_lore(args)
        lore = find!(args)
        if lore.kind_stash?
          return "##{lore.id} is on their pile, so it is theirs to close - leave it active. " \
                 "`revise_lore` if this stretch added to it or said it better."
        end

        status = args["status"].to_s == "done" ? :done : :dropped
        lore.notes.create!(body: args["note"].to_s.strip, source: :companion) if args["note"].to_s.strip.present?
        lore.update!(status: status, check_in_at: nil)
        @touched << lore

        "##{lore.id} #{status}"
      end

      # rubocop:disable Naming/AccessorMethodName -- these are tool NAMES the model
      # calls; the dispatch reads better matching the schema than translating
      # around a cop.
      # The note goes on AFTER the arming, and only if the arming did something.
      #
      # It used to be written first and unconditionally, while `arm` is a no-op
      # whenever `days` is blank - so a call that changed nothing still left a
      # paragraph on the row: a note describing one conversation lands on an
      # unrelated lore from weeks earlier, whose `check_in_at` stays null - so
      # nothing else about the call happened at all, and `read_idea` hands that
      # paragraph back to whoever opens the wrong thread next.
      #
      # Checked before `save!`, because `arm` only assigns.
      def set_check_in(args)
        lore = find!(args)
        # Before `arm`, because `arm` maxes the check-in against it.
        lore.relevant_at = Familiar::Compile.days_from(args["relevant_days"], @now) if args.key?("relevant_days")
        arm(lore, args["days"])
        armed = lore.check_in_at_changed? || lore.relevant_at_changed?
        lore.save!
        note = args["note"].to_s.strip
        lore.notes.create!(body: note, source: :companion) if armed && note.present?
        @touched << lore

        lore.check_in_at ? "##{lore.id} due #{lore.check_in_at.to_date}" : "##{lore.id} not asking again"
      end

      # rubocop:enable Naming/AccessorMethodName

      def watch_for(args)
        lore = find!(args)
        open = lore.status_active? || lore.status_deferred?
        return "##{lore.id} is closed - nothing to watch for" unless open

        if args["when"].blank?
          Familiar::LoreWatch.disarm!(lore)
          @touched << lore
          return "##{lore.id} not watching anything"
        end

        human = Familiar::LoreWatch.arm!(lore, condition: args["when"], target: args["target"])
        @touched << lore

        "##{lore.id} watching: #{human}"
      end

      def find!(args)
        lore = Lore.where(user: @user).find_by(id: args["id"])
        raise "no lore ##{args["id"]}" if lore.nil?

        lore
      end

      # Asking about something is the expensive act here — it interrupts them —
      # so a check-in on trivia is refused however plainly it was asked for, and
      # never lands before the thing it is about is live.
      #
      # Bounded at BOTH ends. The floor refuses one on something too small to
      # interrupt for; the horizon refuses to leave something big waiting for
      # months. `relevant_at` is outside both, by the `max` below — a heavy
      # thing dated three weeks out still lands on the far side of the thing it
      # is about, because the distance is on THAT field and not on this one.
      def arm(lore, days)
        return lore.check_in_at = nil if days.blank?

        lore.kind = :followup if lore.kind_concept?
        return lore.check_in_at = nil unless lore.worth_asking?

        horizon = lore.check_in_horizon_days
        asked   = horizon ? [days.to_i, horizon].min : days
        base    = [Familiar::Compile.days_from(asked, @now), lore.relevant_at].compact.max || @now
        lore.check_in_at = Familiar::CheckIns.place(base, user: @user, now: @now)
      end

      # A follow-up about something dated ahead, with no check-in of its own,
      # is asked about once, in the days after the date: how did it go. Armed
      # here, as it's written, so it is placed and spaced with every other
      # check-in rather than found later by something watching the clock. Only
      # on writing: a `set_check_in` with no days is a decision not to ask, and
      # stays one.
      def arm_after_date(lore)
        return unless lore.relevant_at && lore.relevant_at > @now
        return unless lore.check_in_plannable?

        lore.check_in_at = Familiar::CheckIns.after_date(lore.relevant_at, user: @user, now: @now)
      end
    end
  end
end
