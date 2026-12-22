module MailDeliveries
  # Mail's own SMTP delivery, keeping what the server said.
  #
  # `Mail::Message#deliver` throws the server's reply away, and that reply is
  # the only place Amazon names the mail it accepted ("250 Ok <its id>"), which
  # is the id every later delivery report is filed under. The body mirrors
  # Mail::SMTP#deliver! with the reply asked for, and hands it, or the error, to
  # Reply for the Tracker to read.
  class Smtp < ::Mail::SMTP
    def deliver!(mail)
      response = start_smtp_session { |smtp|
        ::Mail::SMTPConnection.new(connection: smtp, return_response: true).deliver!(mail)
      }
      Reply.keep(response)
      settings[:return_response] ? response : self
    rescue StandardError => e
      # Development sets raise_delivery_errors off, and Mail then swallows this
      # before the Tracker can see it.
      Reply.fail(e)
      raise
    end
  end
end
