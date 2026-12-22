module MailDeliveries
  # The words of a sent mail, read back from the copy kept on S3.
  module Body
    module_function

    # nil when no copy was kept or it can't be read: the page says which.
    def text(delivery)
      return unless delivery.raw.attached?

      parsed = ::Emails::ParseMail.call(::Mail.new(delivery.raw.download))
      parsed.text_part.to_s.strip.presence
    rescue StandardError => e
      Rails.logger.warn("[MailDeliveries::Body] #{delivery.id}: #{e.class}: #{e.message}")
      nil
    end
  end
end
