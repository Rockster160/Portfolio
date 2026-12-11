class IncantationChannel < ApplicationCable::Channel
  def self.broadcast(data, user=User.me)
    packet = data.is_a?(String) ? { say: data } : data
    packet = packet.is_a?(Symbol) ? { data: packet } : packet.as_json

    IncantationChannel.broadcast_to(user, packet)
  end

  def subscribed
    stream_for current_user
    ::Arcana.invoke(User.me, :speak_subscribed)
  end

  def command(data)
    Incantation.speak(current_user, data["words"])
  end
end
