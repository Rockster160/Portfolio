# Inbound SMS forwarded from somewhere other than the phone (POSTing to
# /webhooks/sms). Invokes the generic `:sms` scope so user automations can
# claim it, then falls through to Slack so nothing is silently swallowed.
#
# Carrier parsing deliberately does NOT live here: anything coming off the
# phone arrives on its own invocation (`ups`), and that spell hands the text to
# `Spellbook.UPSPackage` — see Arcana::Runes::Spellbook.
class ReceiveSmsWorker
  include Sidekiq::Worker

  def perform(user_id, text)
    user = ::User.find_by(id: user_id) || ::User.me
    text = text.to_s

    spells = ::Arcana.invoke(user, :sms, { text: text })
    return if spells.any?(&:counterspelled?)

    notify_slack(text)
  end

  def notify_slack(text)
    ::SlackNotifier.notify(
      ">>> #{text.truncate(500)}",
      channel: "#portfolio", username: "SMS-Bot", icon_emoji: ":speech_balloon:",
    )
  end
end
