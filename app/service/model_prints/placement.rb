module ModelPrints
  # Starts a sliced model, or puts it on the print queue.
  #
  # It starts when nothing is printing or in line, and only when the house's
  # Printer says the bed is clear. "Now" goes ahead of whatever is in line. Anything
  # else waits in the queue, which moves on when somebody says the bed is clear.
  class Placement
    # The printer can be cold: Home Assistant powers it on and waits for it.
    START_TIMEOUT = 150
    QUEUE_TIMEOUT = 40

    # Starting is for when it was asked. After a Mini that was off for hours, the
    # person may be nowhere near the printer.
    START_WITHIN = 30.minutes

    # How long one that just started counts as printing, while the printer and the
    # bed catch up with it.
    SETTLING = 5.minutes

    # Waiting its turn is what a queue is for, so it goes without saying.
    IN_LINE = :in_line

    def self.call(print)
      new(print).call
    end

    def initialize(print)
      @print = print
    end

    def call
      return unless claim

      held = hold_reason
      held ? enqueue(held) : start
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

    # Why it can't start, or nil when it can.
    def hold_reason
      return "that was asked a while ago" if @print.created_at < START_WITHIN.ago

      printer = Instance.named(PrinterCommand.owner(@print.user), "Printer")
      return "the bed isn't marked clear" unless printer&.form_of(:bed) == "clear"

      line_reason unless @print.print_now?
    end

    def line_reason
      line = ask(:print_queue_list, {}, QUEUE_TIMEOUT)
      return "the queue couldn't be checked" unless line["ok"]
      return IN_LINE if line["items"].present? || line["current"].present?

      "the queue is paused" if line["paused"]
    rescue PrinterCommand::Unreachable
      "the queue couldn't be checked"
    end

    def start
      return enqueue(busy("another print just started")) unless reserve

      answer = ask(:octoprint_print_path, { path: encoded_path }, START_TIMEOUT)
      unless answer["started"]
        release
        said = "it didn't start: #{refusal(answer)}"
        return enqueue(answer["reason"] == "busy" ? busy(said) : said)
      end

      finish("**#{@print.name}** is printing#{took}.#{extra_copies}")
    rescue PrinterCommand::NoAnswer
      # It may be printing, so it stays reserved.
      raise
    rescue PrinterCommand::Unreachable
      release
      raise
    end

    # Marked as started before the printer is asked, one at a time for the house, so
    # two models sliced together can't both find the printer free.
    def reserve
      PrinterCommand.owner(@print.user).with_lock {
        house = [@print.user_id, *@print.user.chore_household_user_ids]
        next false if ModelPrint.exists?(user_id: house, started_at: SETTLING.ago..)

        @print.update!(started_at: Time.current)
      }
    end

    def release
      @print.update!(started_at: nil)
    end

    # Only worth explaining to somebody who asked for it to start.
    def busy(why)
      @print.print_now? ? why : IN_LINE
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

    # "Now" that couldn't start is as close as it gets: next.
    def enqueue(held)
      timing = @print.print_queued? ? :queued : :up_next
      add(timing, @print.copies)
      place = timing == :up_next ? "next in the queue" : "in the queue"
      copies = " ×#{@print.copies}" if @print.copies > 1
      why = " Not started, since #{held}." unless held == IN_LINE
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
