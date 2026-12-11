# Deprecated! Use Monitors + Arcana instead
class RecentEventsChannel < ApplicationCable::Channel
  def subscribed
    stream_from "recent_events_channel"
  end

  def receive(data)
    data = data.deep_symbolize_keys!

    event = current_user.action_events.create!(
      data.slice(:name, :notes, :timestamp),
    )
    ::Arcana.invoke(
      current_user, :event, event.with_arcana_attrs(action: :added),
      auth: :userpass, auth_id: current_user.id
    )
    ::ActionEventBroadcastWorker.perform_async(event.id)
  end
end
