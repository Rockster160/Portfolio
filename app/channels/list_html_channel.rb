class ListHtmlChannel < ApplicationCable::Channel
  include ListStream

  # What a socket message may change on an item. Ticks from the lists pages go
  # through ListChanges now; this serves pages still open on an older copy.
  RECEIVABLE = [:checked, :name, :category].freeze

  def subscribed
    stream_list(:html_channel)
  end

  def unsubscribed
    # Any cleanup needed when channel is unsubscribed
  end

  def receive(data)
    attrs = data.deep_symbolize_keys[:list_item].to_h
    item = subscribed_list&.list_items&.with_deleted&.find_by(id: attrs[:id])
    return if item.nil?

    was_deleted = item.deleted?
    item.update(attrs.slice(*RECEIVABLE))

    item.notify_arcana(transition(was_deleted, item))
  end

  private

  # Ticking a box on the list page is a socket message whenever the page is
  # connected - the HTTP `update`/`destroy` routes are only the offline
  # fallback - so the commonest way an item leaves a list fired no `:item`
  # trigger at all. Same transition rule as ListItemsController#transition:
  # name what happened to the RECORD, not what the message carried.
  def transition(was_deleted, item)
    return :changed if was_deleted == item.deleted?

    item.deleted? ? :removed : :added
  end
end
