module MailDeliveries
  # One report from Amazon SES about a mail it took: delivered, delayed,
  # bounced, rejected, or marked as spam. Filed on the MailDelivery it is
  # about. A report SES repeats is filed once, by the SNS message it came in.
  #
  # Reads both shapes SES writes: a configuration set's events (`eventType`)
  # and an identity's own notifications (`notificationType`).
  module SesEvent
    module_function

    # Returns the MailDelivery it was filed on, or nil for a mail with no row
    # (one sent before this existed, or by something other than the app).
    def apply(payload, ref: nil)
      payload = payload.to_h
      delivery = find(payload["mail"].to_h)
      return if delivery.nil?

      entries(payload).each { |entry|
        delivery.record!(entry[:state], at: entry[:at], detail: entry[:detail], recipients: entry[:recipients], ref: ref)
      }
      delivery
    end

    def find(mail)
      ses_id = mail["messageId"].to_s.presence
      found = ::MailDelivery.find_by(ses_message_id: ses_id) if ses_id
      return found if found

      ours = message_id(mail)
      return if ours.blank?

      found = ::MailDelivery.where(message_id: ours).newest_first.first
      found&.update!(ses_message_id: ses_id) if ses_id && found&.ses_message_id.blank?
      found
    end

    # The Message-ID the mail went out with, which is the row's own.
    def message_id(mail)
      header = Array(mail["headers"]).find { |row| row["name"].to_s.casecmp?("Message-ID") }
      raw = header&.dig("value").presence || mail.dig("commonHeaders", "messageId")
      raw.to_s.strip.delete_prefix("<").delete_suffix(">").presence
    end

    # What the report says happened, one entry per thing to write down: a
    # bounce names each recipient with its own reason.
    def entries(payload)
      kind = (payload["eventType"] || payload["notificationType"]).to_s
      case kind
      when "Delivery"
        report = payload["delivery"].to_h
        [{
          state:      :delivered,
          at:         time(report["timestamp"]),
          detail:     report["smtpResponse"],
          recipients: Array(report["recipients"]),
        }]
      when "DeliveryDelay"
        report = payload["deliveryDelay"].to_h
        per_recipient(:delayed, report, report["delayedRecipients"]) { |row|
          [report["delayType"], row["diagnosticCode"]]
        }
      when "Bounce"
        report = payload["bounce"].to_h
        per_recipient(:bounced, report, report["bouncedRecipients"]) { |row|
          ["#{report["bounceType"]} bounce", report["bounceSubType"], row["diagnosticCode"]]
        }
      when "Complaint"
        report = payload["complaint"].to_h
        recipients = Array(report["complainedRecipients"]).filter_map { |row| row["emailAddress"] }
        [{
          state:      :complained,
          at:         time(report["timestamp"]),
          detail:     report["complaintFeedbackType"].presence || "Marked as spam",
          recipients: recipients,
        }]
      when "Reject"
        [{ state: :rejected, at: nil, detail: payload.dig("reject", "reason"), recipients: [] }]
      else
        []
      end
    end

    def per_recipient(state, report, rows)
      Array(rows).map { |row|
        {
          state:      state,
          at:         time(report["timestamp"]),
          detail:     yield(row).compact_blank.join(" · "),
          recipients: [row["emailAddress"]].compact,
        }
      }
    end

    def time(value)
      Time.zone.parse(value.to_s) if value.present?
    rescue ArgumentError
      nil
    end
  end
end
