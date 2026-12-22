module MailDeliveries
  # What the SMTP server said about the message being delivered on this thread,
  # carried from MailDeliveries::Smtp to the Tracker wrapped around it.
  module Reply
    module_function

    KEY = :mail_delivery_reply

    # The message id Amazon gives the mail in its "250 Ok <id>".
    SES_ID_RX = /\A250\s+Ok\s+(\S+)/i

    def clear
      ::ActiveSupport::IsolatedExecutionState[KEY] = nil
    end

    def keep(response)
      ::ActiveSupport::IsolatedExecutionState[KEY] = { text: response.respond_to?(:string) ? response.string : response.to_s }
    end

    def fail(error)
      ::ActiveSupport::IsolatedExecutionState[KEY] = { error: error }
    end

    def take
      ::ActiveSupport::IsolatedExecutionState[KEY].tap { clear }
    end

    def ses_id(text)
      text.to_s.strip[SES_ID_RX, 1]
    end
  end
end
