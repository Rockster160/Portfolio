# An automation on a calendar runs as the calendar's owner, so writing what one runs takes more
# than being able to edit the calendar: the person has to have automations, and own the calendar.
# One that's already there can still be renamed, moved in time or checked off by any editor.
module AgendaInvocationGuard
  extend ActiveSupport::Concern

  private

  # `current` is the item or series as it stands (nil for a new one), `target` the calendar it's
  # going to, and `changes` every set of attributes the request writes.
  def guard_invocation!(current:, target:, changes:)
    return unless writes_invocation?(current, target, changes.compact)

    require_feature!(:invoke)
    return if performed? || target.nil? || target.owned_by?(current_user)

    render json: { errors: ["Only the calendar's owner can set what runs on it"] }, status: :forbidden
  end

  def writes_invocation?(current, target, changes)
    was = current&.invocation?
    becomes = changes.any? { |attrs| AgendaItem.invocation_kind?(attrs[:kind]) }
    return true if becomes && !was

    rewritten = changes.any? { |attrs|
      attrs.key?(:invocation_expression) &&
        attrs[:invocation_expression].to_s != current&.invocation_expression.to_s
    }
    return true if rewritten

    was && target.present? && target.id != current.agenda_id
  end
end
