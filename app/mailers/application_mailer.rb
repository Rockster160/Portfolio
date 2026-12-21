class ApplicationMailer < ActionMailer::Base
  default from: "contact@ardesian.com"
  layout "mailer"

  # Build and return the outbound message. Going through ActionMailer rather
  # than a bare `Mail.new` is what applies the SMTP settings configured in the
  # production environment — a raw Mail message would try to deliver through
  # nothing. The HTML is passed as the body directly, so no template or layout
  # is rendered: the words were already composed in the editor.
  def compose(from:, to:, subject:, html_body:, attachments: [])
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
  def calendar_invite(to:, subject:, body:)
    mail(to: to, subject: subject, body: body)
  end

  # A link that sets a new password, for someone who forgot theirs.
  def password_reset(to:, username:, link:)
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
  def calendar_reply(from:, to:, subject:, intro:, ics:)
    attachments["invite.ics"] = {
      mime_type: "text/calendar; method=REPLY; charset=UTF-8",
      content:   ics,
    }

    mail(from: from, to: to, subject: subject, body: intro)
  end
end
