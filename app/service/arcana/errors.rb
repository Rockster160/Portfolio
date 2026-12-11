# A spell that raised, through the same recording and announcing as every other
# failure, so it reaches /system/errors and the Daily Audit. A failed run is
# otherwise only a status on its cast log, which nothing reads.
module Arcana::Errors
  module_function

  # `reported:` is a spell that sent it on purpose with Universal.reportError and
  # kept running, so it says so rather than "failed". `note` is the spell's own
  # word on what it was attempting, and goes in the summary so the errors page
  # shows it.
  def report(exception, spell: nil, user: nil, cast_log: nil, line: nil, note: nil, reported: false)
    name    = spell ? "Spell #{spell.name} (##{spell.id})" : "Arcana code"
    section = spell ? "arcana:spell:#{spell.id}" : "arcana"
    at      = " at `#{line}`" if line.present?
    what    = reported ? "reported an error" : "failed"
    what   += ": #{note}" if note.present?

    SlackNotifier.notify(
      "#{name} #{what}#{at}\n*#{exception.class}*\n#{exception.message}\n" \
      "```#{SlackNotifier.format_exception(exception)}```",
      exception: exception,
      section:   section,
      summary:   "#{name} #{what}",
      user:      user,
      extra:     { cast_log_id: cast_log&.id, line: line.presence&.to_s }.compact,
      tag:       :spell,
    )
  rescue StandardError => e
    Rails.logger.error("[Arcana::Errors] couldn't report #{exception.class}: #{e.class}: #{e.message}")
  end
end
