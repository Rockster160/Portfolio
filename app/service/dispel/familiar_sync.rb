module Dispel
  # Keeps the familiar's own record of what it did in step with a dispel or recast
  # of the interaction: the activity row is marked, and the checklist row it came
  # from flips, so the chat's checkbox never offers to dispel something already
  # dispelled (or shows unticked something a recast put back).
  module FamiliarSync
    module_function

    def dispelled(interaction, note)
      activities = FamiliarActivity.where(interaction_id: interaction.id)
      FamiliarActivity.mark_dispelled!(activities.ids, note: note)
      each_row(activities) { |action, button|
        Familiar::ProposalExecutor.mark_row!(action.id, button["id"], dispelled: true, note: note)
      }
    end

    def recast(interaction)
      activities = FamiliarActivity.where(interaction_id: interaction.id)
      activities.where.not(dispelled_at: nil).update_all(
        dispelled_at: nil,
        dispel_note:  nil,
        updated_at:   Time.current,
      )
      each_row(activities) { |action, button|
        Familiar::ProposalExecutor.mark_row!(action.id, button["id"], dispelled: false)
      }
    end

    def each_row(activities)
      activities.each { |activity|
        action, button = activity.checklist_row
        yield(action, button) if button
      }
    rescue StandardError => e
      Rails.logger.warn("[Dispel::FamiliarSync] #{e.class}: #{e.message}")
    end
  end
end
