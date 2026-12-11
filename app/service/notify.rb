# Saying something to a person outside a conversation: a line on their open pages, a push, a text.
module Notify
  module_function

  def log(*messages)
    PrettyLogger.log(*messages)
  end

  def broadcast(user, msg, channel=:ws)
    return unless user.persisted?
    return if msg.blank?

    case channel
    when :ping
      title, body = msg.to_s.split("\n", 2)
      ::WebPushNotifications.send_to(user, { title: title.presence || msg.to_s, body: body.presence }.compact)
    when :sms then SmsWorker.perform_async(user.phone, msg)
    when :ws then IncantationChannel.broadcast_to(user, { say: msg })
    else
      msg
    end
  end

  # The rest speak to the owner of the house.
  def say(msg, channel=:ws)
    broadcast(User.me, msg, channel)
  end

  def ping(msg, channel=:ping)
    say(msg, channel)
  end

  def sms(msg, channel=:sms)
    say(msg, channel)
  end

  def send(data, channel=:ws)
    return if data.blank?
    return say(data, channel) if channel != :ws

    ActionCable.server.broadcast(:incantation_channel, { data: data })
  end
end
