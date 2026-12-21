Familiar::Talents.register(
  name:        :answer_summons,
  summary:     "Submit one of the app's pending summonses (a survey or form) for them. read_summons " \
               "first; dismissing one is skip_summons.",
  description: <<~TXT,
    Submit one of the app's pending summonses on the person's behalf - the whole
    form at once, however many fields it has.

    ALWAYS call `read_summons` first. It opens the summons the way the page opens
    it, and several summonses build their fields at that moment, so the question
    list from `pending_summonses` can be incomplete. This talent rejects a question
    text it doesn't recognise.

    `id` is the summons's id. `answers` is keyed by the exact question texts
    read_summons returned, with the person's answers as values - a number for a
    scale, one of the listed `choices` for a select or chips, an array (or a
    comma-separated string) for a multi-select, yes/no for a checkbox, the
    words to look for on a search (the best match is picked), and `#rrggbb` for
    a color.

    A color is the thing's real colour: when they've shown you a picture of it,
    read the shade off the picture and send its hex, matched as closely as you
    can - a bright royal blue is not `#0000ff`, and never the form's default.

    A field you leave out keeps whatever the form loaded it with, so leave one
    out only after you've read that value and decided it's right for what they
    said. Correct the ones that aren't - a default is the form's guess, not
    their answer.

    This posts the summons into the thread as an EDITABLE FORM, filled in with
    what you passed. They read it, fix anything you got wrong, and send it - so
    fill in everything you can rather than stopping to ask. A wrong guess costs
    them one tap; a question costs a whole extra exchange. Leave a field out
    only when you have genuinely nothing to go on.
  TXT
  feature:     :summons,
  args:        {
    id:      { type: :integer, required: true, description: "Summons id from pending_summonses" },
    answers: { type: :object,  required: true, description: "Question text => the person's answer" },
  },
  # Rendered as an editable form rather than a checkbox row. A summons is several
  # values at once, and a checkbox can only say yes to what Familiar decided — the
  # form is what lets Familiar guess freely, because every guess is visible and one
  # tap from corrected before anything is written.
  form:        {
    arg:         :answers,
    # Also the resolver: raises if the summons is gone or unanswerable, which is
    # what Turn checks before the model speaks (nothing is submitted here).
    fields:      ->(payload, ctx) {
      summons = ctx.user.summonses.unanswered.find_by(id: payload[:id])
      raise "no pending summons ##{payload[:id]}" if summons.nil?

      form = Familiar::SummonsForm.hydrate(summons, user: ctx.user)
      raise "that summons has no fillable fields - tell them to open it in the app" unless form.answerable?

      # Familiar's answers ride in as the starting values, so the form opens already
      # filled rather than blank.
      prefilled = form.build_response(payload[:answers] || {})
      form.form_fields(prefilled)
    },
    title:       ->(payload, ctx) { ctx.user.summonses.find_by(id: payload[:id])&.question.to_s },
    # Some summonses fill their choices in when they're opened, so a form posted
    # hours ago is showing what was true then.
    refresh:     ->(payload, ctx) {
      summons = ctx.user.summonses.unanswered.find_by(id: payload[:id])
      Familiar::SummonsDelivery.load!(ctx.user, summons) if summons
    },
    # A live duration counts up while the form waits; each tick is the refresh
    # step again, and the push from the summons changing is what shows it.
    ticks:       ->(payload, ctx) {
      summons = ctx.user.summonses.unanswered.find_by(id: payload[:id])
      summons.present? && Familiar::SummonsForm.new(summons).live?
    },
    submit:      "Send it",
    # A field they emptied is sent empty, not refilled with what it opened on.
    keep_blanks: true,
    # The other thing a person does with a survey they didn't ask for. Without
    # it the only way out of a summons Familiar posted was to answer it or leave it
    # sitting in the thread, and skipping meant going back to the app.
    actions:     [
      {
        key:     :skip,
        label:   "Skip",
        style:   :danger,
        talent:  :skip_summons,
        payload: ->(payload, _ctx) { { id: payload[:id] } },
      },
    ],
  },
  confirm:     ->(payload, ctx) {
    summons = ctx.user.summonses.unanswered.find_by(id: payload[:id])
    raise "no pending summons ##{payload[:id]}" if summons.nil?

    form = Familiar::SummonsForm.hydrate(summons, user: ctx.user)
    raise "that summons has no fillable fields - tell them to open it in the app" unless form.answerable?

    response = form.build_response(payload[:answers])
    missing  = form.missing(response)
    raise "#{missing.join(", ")} still needs a value" if missing.any?

    {
      summary:  "Submit \"#{summons.question}\"?",
      resolved: { response: response, title: summons.question, lines: form.summary_lines(response) },
    }
  },
  # The person is confirming a whole form on one tap, so every field it's about
  # to submit goes on the row. `.familiar-msg-action-sublabel` is `pre-line`, so the
  # newlines render as the lines they are.
  label:       ->(payload, _ctx) { { title: payload[:title].to_s.truncate(60), sub: Array(payload[:lines]).join("\n") } },
  # One form, one row. Without this a model that calls twice hands the person two
  # identical checkboxes for the same survey.
  merge_key:   ->(payload) { "answer_summons:#{payload[:id]}" },
  # A summons has one answer, so re-opening it with better values replaces the
  # form above rather than leaving two of the same question in the thread.
  supersedes:  true,
  # Answers belong to one specific summons. There is nothing to replay.
  ritual_step: false,
  # Idempotent on purpose: a merged row runs `count` times, and the person may
  # also have answered it in the app between the proposal and the tap. Landing on
  # an already-answered summons is the end state we wanted either way.
  execute:     ->(payload, ctx) {
    summons = ctx.user.summonses.find_by(id: payload[:id])
    raise "that summons is gone" if summons.nil?
    next { summons_id: summons.id, already: true } if summons.response.present?

    summons.update!(response: payload[:response])
    ::Arcana.invoke(ctx.user, :summons, summons.with_arcana_attrs(status: :complete))
    { summons_id: summons.id }
  },
  receipt:     ->(_result, _ctx) { "Answered it ✓" },
)
