require "English"

module SlackNotifier
  module_function

  # A Slack ping sent while an exception is being HANDLED is a failure report,
  # whatever its wording - so it gets an ErrorReport row as well as a channel.
  #
  # `$ERROR_INFO` - `$!` - is what draws that line, and it draws it without
  # every caller having to say which kind of ping it is sending. It holds the
  # exception for the whole of a rescue, including the frames the rescue calls
  # into, and it is back to nil the moment the rescue ends. So the dozen
  # `notify` calls that live in rescues are all recorded, and the informational
  # ones - mail landing, an SMS arriving, a retry announcing itself - are not in
  # a rescue and stay out of the record.
  #
  # `user:` is the other half of it. A failure is worth very little without
  # saying who it happened for, so every caller with a user in hand passes one.
  #
  # `section:` and `summary:` are for a caller that reports on behalf of
  # something else - a failed request, a failed job - whose own file and line
  # would group every failure it ever reports as one. They say where it really
  # happened and what to group it by, in place of the ping's full text. `tag:`
  # says which of those it is (see ErrorReport::TAGS).
  def notify(
    message,
    channel: "#portfolio",
    username: "Portfolio-Bot",
    icon_emoji: ":blackmage:",
    attachments: [],
    user: nil,
    section: nil,
    summary: nil,
    extra: {},
    tag: :rescue,
    exception: $ERROR_INFO)
    return deliver(message, channel, username, icon_emoji, attachments) if exception.nil?

    # Recorded first, so the alert can end at a link to the whole row instead of
    # at whatever fitted in a message, and so the row's own history can say
    # whether this one is worth announcing at all. `record!` answers nil rather
    # than raising, so a row that can't be written costs the link and never the
    # alert.
    row = record_failure(summary || message, exception, user, section || caller_section, extra, tag)
    # With no row there is no history to judge by, so it goes out. A failure
    # that couldn't be written down must not also go unsaid.
    repeat = (row ? row.announcement : { reason: :new })
    return nil if repeat.nil?

    body = [message, ErrorReport.repeat_note(repeat), trailer(user, row)].compact_blank.join("\n")
    sent = deliver(body, channel, username, icon_emoji, attachments)
    row&.announced!(sent) if sent
    sent
  end

  # Where it actually goes. Answers the channel it was handed to, or nil when
  # nothing left the process - which is what stops a row being stamped as
  # announced in an environment that announces nothing. Only production
  # announces: a laptop running the same schedules shares the channel, and its
  # failures read there as production's.
  def deliver(message, channel, username, icon_emoji, attachments)
    unless Rails.env.production?
      puts("\e[31mSlack: #{message}\e[0m")
      return nil
    end

    SlackWorker.perform_async(message, channel, username, icon_emoji, attachments)
    channel
  end

  def err(exception, message="Error: ", channel: "#portfolio", username: "Portfolio-Bot", icon_emoji: ":blackmage:", attachments: [], user: nil, section: nil)
    SlackNotifier.notify(
      "#{message}\n*#{exception}*\n#{exception.message}\n" \
      "```#{format_exception(exception)}```",
      exception: exception,
      user:      user,
      section:   section,
    )
  end

  # Who it happened for, and where the rest of it is. One line at the end, so
  # the message above it still reads the way whoever wrote it meant.
  #
  # The NAME does not depend on the row: an alert that can't say who a failure
  # happened for is most of the way to useless, and that must not be what a
  # failed insert costs. Only the link is the row's to give.
  #
  # The tags say which side and which funnel at a glance, and the environment
  # comes from this process when there is no row to read it from.
  def trailer(user, row)
    [ErrorReport.who(user), row&.tags || Rails.env, row&.slack_ref].compact.join(" · ").prepend("— ")
  end

  def record_failure(message, exception, user, section, extra, tag)
    ErrorReport.record!(
      section: section, exception: exception, message: message, user: user, extra: extra, tag: tag,
    )
  end

  # Enough frames to see where it went wrong. A deep stack - Arcana nests a frame
  # per block - runs long enough that Slack splits the post, and the link in
  # the trailer goes to the row holding all of it.
  BACKTRACE_LINES = 12

  def format_exception(exception)
    focused = Array(exception.backtrace).select { |l| l.include?("/app/") }
    lines = focused.first(BACKTRACE_LINES).map { |line| line[/releases\/\d+(.*)/, 1] || line }
    lines << "… #{focused.length - BACKTRACE_LINES} more" if focused.length > BACKTRACE_LINES
    lines.join("\n")
  end

  # Taken from this file rather than from Rails.root, so a deploy running out of
  # a release directory still recognises its own frames.
  APP_ROOT = File.expand_path("../..", __dir__).freeze

  # Who was reporting, in the form a person reads a report in: the file and the
  # line, rather than the top of a backtrace that belongs to whatever raised.
  # Gem frames are passed over - a callback or a middleware sitting between the
  # rescue and here is not the thing that reported.
  def caller_section
    frame = caller_locations.find { |loc|
      loc.path != __FILE__ && loc.path.start_with?(APP_ROOT) && loc.path.exclude?("/vendor/")
    }
    frame.nil? ? "slack" : "#{File.basename(frame.path, ".rb")}:#{frame.lineno}"
  end
end
