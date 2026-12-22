module MailDeliveries
  # Writes a MailDelivery for each email the app sends, around the send itself
  # (ApplicationMailer's `around_deliver`), so every mail is on record whichever
  # path sent it, a new mailer action included.
  #
  # Keeping the record never gets in the way of the mail: a write that fails is
  # reported and the send goes ahead, and a send that fails still raises to its
  # caller exactly as it did before, once the row says so.
  module Tracker
    module_function

    # `context` is what the mailer action said about the mail (see
    # ApplicationMailer#log_delivery): who it went out for, what it was about,
    # and whether its body is fit to keep.
    def around(message, kind:, context: {})
      return yield unless message.perform_deliveries

      delivery = start(message, kind: kind, context: context)
      keep_reply(message)
      Reply.clear
      begin
        yield
      rescue StandardError => e
        Reply.clear
        failed(delivery, e)
        raise
      end
      reply = Reply.take
      reply&.dig(:error) ? failed(delivery, reply[:error]) : sent(delivery, message, reply)
    end

    # Sends this message through the SMTP delivery that keeps the server's
    # reply, with the settings it already had. Other deliveries (the test
    # mailer, a file) are left as they are and simply have no reply.
    def keep_reply(message)
      method = message.delivery_method
      return unless method.instance_of?(::Mail::SMTP)

      message.delivery_method(Smtp, method.settings)
    end

    def start(message, kind:, context:)
      # Mail only gives a message its Message-ID as it goes out; set here, the
      # row and the mail carry the same one.
      message.add_message_id if message.message_id.blank?
      ::MailDelivery.create!(
        user:          context[:user],
        record:        context[:record],
        kind:          kind,
        state:         :sending,
        from_address:  Array(message.from).first,
        to_addresses:  Array(message.to),
        cc_addresses:  Array(message.cc),
        bcc_addresses: Array(message.bcc),
        subject:       message.subject.to_s,
        message_id:    message.message_id,
        body_kept:     context.fetch(:keep_body, true),
        events:        [{ "state" => "sending", "at" => Time.current.iso8601(3) }],
      )
    rescue StandardError => e
      report(e, context[:user])
      nil
    end

    def sent(delivery, message, reply)
      return if delivery.nil?

      text = reply&.dig(:text).to_s.strip.presence
      delivery.update!(smtp_reply: text, ses_message_id: Reply.ses_id(text), sent_at: Time.current)
      delivery.record!(:sent, detail: text)
      keep_body(delivery, message)
    rescue StandardError => e
      report(e, delivery&.user)
    end

    def failed(delivery, error)
      return if delivery.nil?

      delivery.update!(
        error_class:   error.class.name,
        error_message: error.message.to_s.truncate(2_000),
        failed_at:     Time.current,
      )
      delivery.record!(:failed, detail: "#{error.class.name}: #{error.message.to_s.truncate(300)}")
    rescue StandardError => e
      report(e, delivery&.user)
    end

    # The message as it went out, for reading back later. Not kept for mail
    # whose body is a key to something, like a password reset link.
    def keep_body(delivery, message)
      return unless delivery.body_kept?

      delivery.raw.attach(
        io:           StringIO.new(message.to_s),
        filename:     "mail-delivery-#{delivery.id}.eml",
        content_type: "message/rfc822",
      )
    end

    def report(error, user)
      ::ErrorReport.record!(section: "mail_deliveries.tracker", exception: error, user: user)
    rescue StandardError
      nil
    end
  end
end
