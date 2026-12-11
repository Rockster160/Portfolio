# Deprecated! Use Monitors + Arcana instead
class FitnessChannel < ApplicationCable::Channel
  def subscribed
    stream_from "fitness_channel"
  end

  def request(_data)
    ::FitnessBroadcast.broadcast
  end
end
