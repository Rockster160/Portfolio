module ScheduleCondition
  # The `press` kind: which press of a button started this run. Nothing is
  # looked up - the caller that ran from the button hands the press in, and a
  # run with none can't answer it.
  module Press
    module_function

    # A remote's numbered buttons report "hold-3", so that is a press too.
    def normalize(data)
      press = data[:press].to_s.strip.downcase
      return { press: press } if press.match?(::Familiar::Commands::PRESS_RX)

      raise "a press condition is single, double or hold"
    end

    def answer(data, press)
      raise "no button press started this run" if press.blank?

      same = press.to_s.strip.casecmp?(data[:press])
      data[:expect] == :is_not ? !same : same
    end

    def validate!(presses)
      raise "a press condition only works on something a button runs" unless presses
    end

    def phrase(data)
      "it's #{data[:expect] == :is_not ? "not a" : "a"} #{data[:press]} press"
    end
  end
end
