module Familiar
  # Applying an edit_agenda_item change to a chore's calendar entry: the entry
  # is drawn from the chore, so the change goes to the chore, the same as one
  # made on the calendar itself (ChoreAgenda.apply!). The entry is left for the
  # redraw rather than written here, so a dispel puts the chore back and the
  # entry follows.
  module ChoreEntryEdit
    module_function

    # Arguments with no place on a chore. Written to the entry, the next redraw
    # would undo them.
    FIXED = %i[leave_at duration location arrive_early travel_by calendar tentative series].freeze

    def call(payload)
      item = AgendaItem.find(payload[:agenda_item_id])
      chore = Chore.find(payload[:chore_id])
      off = payload[:cancelled].to_s == "true"
      day = (Date.parse(payload[:chore_day].to_s) if payload[:chore_day].present?)
      before = { name: chore.name, show_on_agenda: chore.show_on_agenda, marked_due_at: chore.marked_due_at }

      ChoreAgenda.apply!(chore, user: item.agenda.user, date: day, name: payload[:title], off: off)
      chore.reload
      changed = before.keys.reject { |key| chore.public_send(key) == before[key] }
      { agenda_item_id: item.id, chore_id: chore.id, chore_fields: changed }
    end

    def receipt(result, ctx)
      chore = Chore.find_by(id: result[:chore_id])
      return "Updated that chore ✓" if chore.nil?

      fields = Array(result[:chore_fields]).map(&:to_sym)
      return "Took #{chore.name} off the calendar ✓" if fields.include?(:show_on_agenda)

      parts = []
      parts << "renamed #{chore.name}" if fields.include?(:name)
      if fields.include?(:marked_due_at) && chore.marked_due_at
        parts << "due #{ctx.friendly_future(chore.marked_due_at, all_day: true)}, all day on the calendar"
      end
      return "#{chore.name} is already like that ✓" if parts.empty?

      "#{chore.name}: #{parts.join(", ")} ✓"
    end
  end
end
