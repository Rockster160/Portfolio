class Incantation::Tesla < Incantation::Action
  def self.reserved_words
    [:car, :tesla]
  end

  def attempt
    return unless valid_words?
    raise Incantation::Error.not_allowed unless @user&.me?

    cmd, params = parse_cmd_and_params
    response = TeslaCommand.quick_command(cmd, params)

    return response.presence || "Sent to Tesla"
  end

  def valid_words?
    return false if @rx.match_any_words?(@msg, @current_reserved_words)

    @rx.match_any_words?(@msg, *car_strict_commands)
  end

  def car_strict_commands
    [
      :doors,
      :door,
      :windows,
      :window,
      :car,
      :tesla,
      :passenger,
      :seat,
      :update,
      :reload,
      :boot,
      :trunk,
      :frunk,
      :honk,
      :horn,
      :vent,
      :defrost,
      :climate,
      :sentry,
      :port,
    ]
  end

  def car_soft_commands
    [
      *car_strict_commands,
      :off,
      :stop,
      :on,
      :start,
      :close,
      :shut,
      :lock,
      :unlock,
      :temp,
      :cool,
      :heat,
      :warm,
      :find,
      :where,
      :charge,
      :charging,
      :steering,
      :wheel,
    ]
  end

  def parse_cmd_and_params
    words = @msg.downcase
    cmd = nil
    if words.match?(/#{@rx.words(:the, :my)} (\w+)$/)
      end_word = words[/\w+$/]
      words[/#{@rx.words(:the, :my)} (\w+)$/] = ""
      words = "#{end_word} #{words}"
    end

    words = words.gsub(@rx.words(:car, :tesla), "")
    words = words.gsub(/where'?s?( is)?/, "find")
    words = words.gsub(/[^a-z0-9 ]/i, "")

    if @rx.match_any_words?(words, :open, :vent)
      words = words.gsub(@rx.words(:open), "") # Leave the vent word, if it's there
      words = "#{words} open"
    end

    words = words.gsub(/(.+)(#{@rx.words(car_soft_commands)})/) { |_found|
      cmd = Regexp.last_match(2)
      Regexp.last_match(1).to_s
    }

    words = words.gsub(@rx.words(:the, :set, :to, :is, :my, :me), "").squish

    [cmd, words].map(&:presence).compact # If no cmd, use the words
  end
end
