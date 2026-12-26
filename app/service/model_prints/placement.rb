module ModelPrints
  # Puts a sliced model on the print queue, or starts it.
  #
  # The queue moves on only when somebody says the bed is clear, so nothing here
  # starts a queued print. "Now" starts one itself, and only when the house's
  # Printer says the bed is clear; the printer refuses on its own if it's busy.
  class Placement
    # The printer can be cold: Home Assistant powers it on and waits for it.
    START_TIMEOUT = 150
    QUEUE_TIMEOUT = 40

    # "Now" was about when it was asked. After a Mini that was off for hours, the
    # person may be nowhere near the printer.
    NOW_LASTS = 30.minutes

    def self.call(print)
      new(print).call
    end

    def initialize(print)
      @print = print
    end

    def call
      return unless claim
      return enqueue(@print.timing.to_sym) unless @print.print_now?

      held = hold_reason
      held ? enqueue(:up_next, held) : start
    rescue PrinterCommand::NoAnswer
      # It may well have landed, so asking again could print it twice.
      @print.fail!("the printer never said whether it took it. Check it before sending it again")
    rescue PrinterCommand::Unreachable => e
      @print.fail!("#{e.message.delete_suffix(".")}. It's sliced and on the printer as #{@print.path}")
    end

    private

    def claim
      @print.with_lock { @print.sliced? && @print.update!(status: :placing) }
    end

    def hold_reason
      return "that was asked a while ago" if @print.created_at < NOW_LASTS.ago

      printer = Instance.named(PrinterCommand.owner(@print.user), "Printer")
      "the bed isn't marked clear" unless printer&.form_of(:bed) == "clear"
    end

    def start
      answer = ask(:octoprint_print_path, { path: encoded_path }, START_TIMEOUT)
      return enqueue(:up_next, "it didn't start: #{refusal(answer)}") unless answer["started"]

      @print.update!(started_at: Time.current)
      finish("**#{@print.name}** is printing#{took}.#{extra_copies}")
    end

    # One is on the bed; any others wait for it to be cleared. The one that started
    # is still good news when these don't make it.
    def extra_copies
      more = @print.copies - 1
      return unless more.positive?

      add(:up_next, more)
      " #{more} more in the queue."
    rescue PrinterCommand::Unreachable => e
      " The other #{more} may not be in the queue: #{e.message.delete_suffix(".")}."
    end

    def enqueue(timing, held=nil)
      add(timing, @print.copies)
      place = timing == :up_next ? "next in the queue" : "in the queue"
      copies = " ×#{@print.copies}" if @print.copies > 1
      why = " Not started, since #{held}." if held
      finish("**#{@print.name}**#{copies} is #{place}#{took}.#{why} It prints once the bed is cleared.")
    end

    def add(timing, copies)
      queued = {
        file:     @print.path,
        copies:   copies,
        position: timing == :up_next ? :top : :bottom,
        source:   @print.user.username,
      }
      answer = ask(:print_queue_add, queued, QUEUE_TIMEOUT)
      raise PrinterCommand::Unreachable, refusal(answer) unless answer["ok"]

      @print.update!(queue_item: answer.dig("item", "id"))
    end

    def ask(script, variables, timeout)
      PrinterCommand.ask(@print.user, script, variables, timeout: timeout)
    end

    def refusal(answer)
      said = answer["message"].presence || answer["reason"].presence || "the printer gave no reason"
      said.to_s.squish.delete_suffix(".")
    end

    # The form Home Assistant hands on to the printer: each step of the path escaped.
    def encoded_path
      @print.path.split("/").map { |step| ERB::Util.url_encode(step) }.join("/")
    end

    def took
      length = ::Familiar::PrintHistory.duration(@print.seconds)
      " (#{length})" if length
    end

    def finish(text)
      @print.update!(status: :done, finished_at: Time.current)
      ModelPrints.tell(@print, text)
    end
  end
end
