Familiar::Talents.register(
  name:        :check_sent_mail,
  summary:     "Check whether an email the app SENT for them went through - a calendar invite, " \
               "an email they had you write, an invite answer: sent, delivered, bounced or failed.",
  description: <<~TXT,
    Look up the mail the app sent on their behalf and what became of each one:
    the emails they had you write, their answers to invites, the welcome a
    person gets when added to a shared calendar, and their password reset
    mail. Each comes back with where it got to - sending, sent, delivered,
    delayed, bounced, rejected, marked as spam, or didn't send - and why, when
    it went wrong.

    - "did Block ever get the calendar invite?"
    - "did my email to the landlord go through?"
    - "why didn't the invite reach her?"
    - "did the reset email go out?"

    `to` is an address, part of one, or the username of someone with an
    account. `subject` is words from the subject line. `after` is a date,
    YYYY-MM-DD. Omit them all for the most recent. Newest first.

    "Sent" means Amazon took it and nothing has been heard back yet;
    "delivered" means the receiving server accepted it - not that it was read
    or that it missed their spam folder. "Didn't send" is the app's own
    failure, and the reason says what to fix; nobody received it.

    Results come straight back in this same turn. Answer with the one they
    asked about: who it went to, where it got to and when.
  TXT
  feature:     :email,
  args:        {
    to:      { type: :string,  required: false, description: "Address, part of one, or a username it went to" },
    subject: { type: :string,  required: false, description: "Words in the subject line" },
    after:   { type: :string,  required: false, description: "Sent on or after this date, YYYY-MM-DD" },
    limit:   { type: :integer, required: false, default: Familiar::SentMail::LIMIT, description: "How many (1-20)" },
  },
  auto:        true,
  answers:     true,
  confirm:     ->(_payload, _ctx) { { summary: "Check sent mail", resolved: {} } },
  label:       ->(_payload, _ctx) { "Sent mail" },
  execute:     ->(payload, ctx) {
    found = Familiar::SentMail.call(
      user:    ctx.user,
      to:      payload[:to],
      subject: payload[:subject],
      after:   payload[:after],
      limit:   payload[:limit] || Familiar::SentMail::LIMIT,
    )

    {
      mail: found,
      how:  (
        if found.any?
          "Newest first. Answer about the one they meant, in your own words: who, where it got " \
            "to, when. Give `trouble` in plain words when it's there. A retry is its own row, so " \
            "a failure followed by a later delivery to the same person means it did get there."
        else
          "Nothing the app sent matches. Say so plainly: it means no mail went out from here, " \
            "which is different from one going out and getting lost."
        end
      ),
    }
  },
)
