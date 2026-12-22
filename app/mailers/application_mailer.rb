class ApplicationMailer < ActionMailer::Base
  default from: "contact@ardesian.com"
  layout "mailer"

  # Every send leaves a MailDelivery, whichever action built the mail.
  around_deliver :track_delivery

  # Build and return the outbound message. Going through ActionMailer rather
  # than a bare `Mail.new` is what applies the SMTP settings configured in the
  # production environment — a raw Mail message would try to deliver through
  # nothing. The HTML is passed as the body directly, so no template or layout
  # is rendered: the words were already composed in the editor.
  def compose(from:, to:, subject:, html_body:, attachments: [], for_user: nil)
    log_delivery(user: for_user)
    attachments.each do |file|
      next if file.blank?

      self.attachments[file.original_filename] = file.read
    end

    mail(
      from:         from,
      to:           to,
      subject:      subject,
      content_type: "text/html",
      body:         html_body,
    )
  end

  # The welcome to a shared calendar (CalendarInvite), already written out.
  def calendar_invite(to:, subject:, body:, for_user: nil, about: nil)
    log_delivery(user: for_user, record: about)
    mail(to: to, subject: subject, body: body)
  end

  # A link that sets a new password, for someone who forgot theirs.
  def password_reset(to:, username:, link:, for_user: nil)
    # The link signs whoever holds it in, so the body isn't kept.
    log_delivery(user: for_user, record: for_user, keep_body: false)
    body = <<~TEXT
      Hi #{username},

      To set a new password, open this link within the hour:

      #{link}

      If you didn't ask for this, you can ignore it. Your password stays as it is.
    TEXT
    mail(to: to, subject: "Reset your password", body: body)
  end

  # An RSVP to an invite that arrived as a .ics. The words are a courtesy - what
  # the organizer's calendar actually reads is the attached event, and it only
  # reads it because `method=REPLY` is on the part's own content type. Sent as
  # plain text so the calendar part is the only thing in the message worth
  # parsing. See Emails::InviteReply.
  def calendar_reply(from:, to:, subject:, intro:, ics:, for_user: nil, about: nil)
    log_delivery(user: for_user, record: about)
    attachments["invite.ics"] = {
      mime_type: "text/calendar; method=REPLY; charset=UTF-8",
      content:   ics,
    }

    mail(from: from, to: to, subject: subject, body: intro)
  end

  private

  def track_delivery(&)
    MailDeliveries::Tracker.around(message, kind: action_name.to_s, context: @delivery_log.to_h, &)
  end

  # What the action says about its mail, for the MailDelivery: who it went out
  # for, what it was about, and whether its body may be kept.
  def log_delivery(user: nil, record: nil, keep_body: true)
    @delivery_log = { user: user, record: record, keep_body: keep_body }
  end
end
