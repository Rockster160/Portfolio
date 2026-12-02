module Undo
  # Keeps Buddy's own record of what it did in step with an undo or redo of
  # the interaction: the activity row is marked, and the checklist row it came
  # from flips, so the chat's checkbox never offers to undo something already
  # undone (or shows unticked something a redo put back).
  module BuddySync
    module_function

    def undone(interaction, note)
      activities = BuddyActivity.where(interaction_id: interaction.id)
      BuddyActivity.mark_undone!(activities.ids, note: note)
      each_row(activities) { |action, button|
        Buddy::ProposalExecutor.mark_row!(action.id, button["id"], undone: true, note: note)
      }
    end

    def redone(interaction)
      activities = BuddyActivity.where(interaction_id: interaction.id)
      activities.where.not(undone_at: nil).update_all(
        undone_at:  nil,
        undo_note:  nil,
        updated_at: Time.current,
      )
      each_row(activities) { |action, button|
        Buddy::ProposalExecutor.mark_row!(action.id, button["id"], undone: false)
      }
    end

    def each_row(activities)
      activities.each { |activity|
        action, button = activity.checklist_row
        yield(action, button) if button
      }
    rescue StandardError => e
      Rails.logger.warn("[Undo::BuddySync] #{e.class}: #{e.message}")
    end
  end
end
