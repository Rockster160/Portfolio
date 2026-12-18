class Incantation::Printer < Incantation::Action
  def self.reserved_words
    [:printer]
  end

  def attempt
    return unless valid_words?
    raise Incantation::Error.not_allowed unless @user&.admin?

    response = PrinterCommand.command(@user, @msg)

    return response.presence || "Sent to Printer"
  rescue PrinterCommand::Unreachable => e
    e.message
  end

  def valid_words?
    @rx.match_any_words?(@msg, *printer_commands)
  end

  def printer_commands
    [
      :preheat,
      :printer,
    ]
  end
end
