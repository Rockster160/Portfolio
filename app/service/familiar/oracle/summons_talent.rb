module Familiar
  module Oracle
    # Opens one of the app's pending Summons the way the page opens it, so Familiar
    # can see the real fields instead of the skeleton stored on the row.
    #
    # A ROUND-TRIP talent, like ContextTalent: the output goes back to the model,
    # which then either fills the gaps from what the person said and calls
    # `answer_summons`, or asks about them in prose. Deliberately NOT in
    # Familiar::Talents — Turn treats every registry talent as a checklist row, and
    # reading a form should never put a checkbox in front of anyone.
    class SummonsTalent
      NAME = :read_summons

      DESCRIPTION = <<~TXT.freeze
        Open one of the app's pending summons and see its real fields - every
        question, its type, its choices, and whatever value it already loads
        with. Call this BEFORE answer_summons, always: several summons build
        their fields when they're opened, so the question list you saw in
        `pending_summonses` can be incomplete or stale, and answer_summons will
        refuse a field it doesn't recognise.

        Pass the summons `id`. Leave it null if they have only one pending and
        they just said "that summons", "that prompt" or "the survey".
      TXT

      # What to do with what came back. Lives on the output rather than in the
      # description because it's about the STATE of this particular form.
      GUIDANCE = <<~TXT.freeze
        Fill this in and send it. They get the whole form, editable, before
        anything is submitted - so a wrong guess costs them one tap to fix, and
        stopping to ask costs them a whole extra exchange. Guess.

        1. `needs_value` is empty. Fill each from what they told you, from the
        summons' own title, or from a reasonable inference. Only leave one blank
        if you genuinely have nothing to go on - a survey of 0-100 mood scales
        wants their real numbers, not invented ones.

        2. `defaulted` holds a value the FORM supplied rather than one they gave
        you. Read each and correct any that doesn't match what they said - a
        computed Duration is wrong if they told you it was quick. Having a value
        is not the same as being correct.

        A `color` field wants `#rrggbb`. If they showed you a picture of the
        thing, read its colour off the picture and send that hex - the
        form's own colour is a placeholder, never theirs.

        3. TIMESTAMPS are not on that list on purpose. When? / Timestamp /
        Started records when the thing actually happened and is already right.
        Leave it alone unless they specifically give you a different time.

        Then call answer_summons with `answers` keyed by these exact question
        texts. Do NOT ask about gaps first - the form is the ask. If something
        is a genuine coin flip, say so in your reply and let them fix it in the
        field.
      TXT

      def self.schema
        {
          type:        :function,
          name:        NAME,
          description: DESCRIPTION.strip.gsub(/\s*\n\s*\n\s*/, " ").gsub(/\s+/, " "),
          strict:      true,
          parameters:  {
            type:                 :object,
            properties:           {
              id: {
                type:        [:integer, :null],
                description: "Summons id from pending_summonses. Null picks the only pending one.",
              },
            },
            required:             [:id],
            additionalProperties: false,
          },
        }
      end

      def initialize(user, conversation)
        @user         = user
        @conversation = conversation
      end

      # Returns the JSON string handed back as the function_call_output.
      def call(args)
        summons = resolve(args)
        return JSON.generate(summons) if summons.is_a?(Hash) # an error or a pick-one list

        form = Familiar::SummonsForm.hydrate(summons, user: @user)
        return JSON.generate(unanswerable(summons)) unless form.answerable?

        JSON.generate({
          id:          summons.id,
          title:       form.title,
          fields:      form.fields,
          needs_value: form.needs_value,
          defaulted:   form.defaulted,
          next:        GUIDANCE.strip.gsub(/\s*\n\s*\n\s*/, " ").gsub(/\s+/, " "),
        })
      rescue StandardError => e
        Familiar::Errors.report(
          section:   "oracle.summons_talent",
          exception: e,
          user:      @user,
          extra:     { conversation_id: @conversation.id },
        )
        JSON.generate({ error: "couldn't open that summons" })
      end

      private

      def resolve(args)
        id = args.is_a?(Hash) ? (args["id"] || args[:id]) : nil
        return find(id) if id.present?

        pending = @user.summonses.unanswered.order(created_at: :desc).limit(10).to_a
        return { error: "nothing pending right now" } if pending.empty?
        return pending.first if pending.one?

        {
          choose: pending.map { |summons| { id: summons.id, title: summons.question } },
          next:   "More than one is pending. Ask which they mean, or call read_summons again with the id.",
        }
      end

      def find(id)
        @user.summonses.unanswered.find_by(id: id) ||
          { error: "no pending summons ##{id} - it may already be answered" }
      end

      def unanswerable(summons)
        {
          id:    summons.id,
          title: summons.question,
          error: "this one has no fillable fields - tell them to open it in the app",
        }
      end
    end
  end
end
