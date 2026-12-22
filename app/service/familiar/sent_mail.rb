module Familiar
  # The mail the app sent for someone, and what became of each: the rows a
  # companion reads to answer "did that go through?".
  #
  # Only the person's own: what they wrote, the invites they answered, the
  # calendar welcomes for people they shared with, their own reset mail.
  module SentMail
    module_function

    LIMIT = 8
    MAX = 20

    def call(user:, to: nil, subject: nil, after: nil, limit: LIMIT)
      scope = ::MailDelivery.where(user: user).newest_first.includes(:record)
      scope = recipient(scope, to) if to.present?
      scope = scope.where("mail_deliveries.subject ILIKE ?", like(subject)) if subject.present?
      since = (user.parse_time(after.to_s) if after.present?)
      scope = scope.where(created_at: since.beginning_of_day..) if since
      scope.limit(limit.to_i.clamp(1, MAX)).map { |delivery| row(delivery, user) }
    end

    def like(text)
      "%#{::MailDelivery.sanitize_sql_like(text.to_s.squish)}%"
    end

    # An address, part of one, or the username of someone with an account, whose
    # address the mail went to.
    def recipient(scope, to)
      text = to.to_s.squish
      emails = ::User.where("username ILIKE ?", text).where.not(email: [nil, ""]).pluck(:email)
      matched = scope.matching(text)
      return matched if emails.empty?

      matched.or(scope.where("mail_deliveries.to_addresses && ARRAY[?]::varchar[]", emails))
    end

    def row(delivery, user)
      zone = user.timezone
      when_at = ->(time) { time&.in_time_zone(zone)&.strftime("%a %b %-d, %-I:%M %p") }
      {
        id:        delivery.id,
        what:      delivery.kind_label,
        subject:   delivery.subject,
        to:        delivery.addresses,
        state:     delivery.label,
        started:   when_at[delivery.created_at],
        delivered: when_at[delivery.delivered_at],
        trouble:   (trouble(delivery) if delivery.trouble?),
        page:      ("/system/mail/#{delivery.id}" if user.me?),
      }.compact
    end

    # The reason, in the words it arrived in: the SMTP error, or the last
    # report Amazon sent about it.
    def trouble(delivery)
      return "#{delivery.error_class}: #{delivery.error_message}".truncate(300) if delivery.failed?

      delivery.events.reverse.find { |event| event["state"] == delivery.state }&.dig("detail")
    end
  end
end
