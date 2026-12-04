# "undo" and "redo" over interactions.
#
# `Undo.call(user)` walks back the newest thing the person did - a direct
# interaction, never something the background did on its own - and every
# change it set off, newest first. `Undo.call(user, "shower")` picks the
# newest one matching instead. Both answer in words, naming what was put back
# and anything that couldn't be.
#
# A redo is an undo of an undo: the undo's own interaction recorded every
# change it made, so walking THAT back restores the original.
#
# Neither reaches past the interaction it walks: one that would delete a row
# something else has since hung rows off is refused whole (Undo::Dependents).
module Undo
  module_function

  # Raised before anything is put back. The message is the reply.
  class Blocked < StandardError; end

  REVERTING_KEY = :undo_reverting
  # While an undo is putting things back, the Jil bus stays quiet: the effects
  # already hold every write the original chain's listeners made, and letting
  # them react again would do it all a second time. These two only redraw
  # views from current state, so they still run (and coalesce).
  VIEW_TRIGGERS = [:monitor, :schedule].freeze

  def call(user, filter=nil)
    filter = filter.to_s.squish.presence
    target = Finder.newest(user, filter)
    return revert!(target).reply if target

    filter ? %(Nothing matching "#{filter}" to undo) : "Nothing to undo"
  rescue Blocked => e
    e.message
  end

  def redo(user)
    undo = Finder.newest_undo(user)
    return "Nothing to redo" if undo.nil?

    target = undo.reverts
    result = Walk.new(user, undo, title: target.title, redoing: true).call
    Interaction.transaction do
      undo.update!(undone_at: Time.current, undo_id: result.interaction&.id)
      target.update!(undone_at: nil, undo_id: nil)
    end
    BuddySync.redone(target)
    result.reply
  rescue Blocked => e
    e.message
  end

  # Raises Blocked when walking the interaction back would reach past it.
  # Several walked together are all checked before any of them starts.
  def check!(interaction, title: interaction.title, redoing: false)
    reason = Dependents.blocking(interaction)
    return if reason.nil?

    raise Blocked, "Couldn't #{redoing ? "redo" : "revert"} #{title}: #{reason}"
  end

  # Walks back one interaction and marks it undone. Also what unticking a
  # Buddy checklist row does, so the row and "undo" never disagree.
  def revert!(target)
    result = Walk.new(target.user, target, title: target.title).call
    target.update!(undone_at: Time.current, undo_id: result.interaction&.id)
    BuddySync.undone(target, result.reply)
    result
  end

  def reverting
    previous = Thread.current[REVERTING_KEY]
    Thread.current[REVERTING_KEY] = true
    yield
  ensure
    Thread.current[REVERTING_KEY] = previous
  end

  def reverting?
    !!Thread.current[REVERTING_KEY]
  end

  def suppressed?(trigger)
    reverting? && VIEW_TRIGGERS.exclude?(trigger.to_s.to_sym)
  end
end
