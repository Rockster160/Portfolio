# One event as the page reads it, with whether whoever is signed in can change
# it. Every answer about a single event goes through here, so an event someone
# was only asked to never comes back to their page as one they can edit.
module AgendaItemJson
  private

  def agenda_item_json(item)
    item.serialize(viewer: current_user).merge(
      editable: current_user.editable_agendas.exists?(id: item.agenda_id),
    )
  end
end
