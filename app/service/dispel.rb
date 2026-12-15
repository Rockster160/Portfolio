# Dispel and recast over interactions.
#
# `Dispel.call(user)` walks back the newest thing the person did - a direct
# interaction, never something the background did on its own - and every
# change it set off, newest first. `Dispel.call(user, "shower")` picks the
# newest one matching instead. Both answer in words, naming what was put back
# and anything that couldn't be.
#
# A recast is a dispel of a dispel: the dispel's own interaction recorded every
# change it made, so walking THAT back restores the original.
#
# Neither reaches past the interaction it walks: one that would delete a row
# something else has since hung rows off is refused whole (Dispel::Dependents).
module Dispel
  module_function

  # Raised before anything is put back. The message is the reply.
  class Blocked < StandardError; end

  REVERTING_KEY = :dispel_reverting
  # While a dispel is putting things back, the Arcana bus stays quiet: the effects
  # already hold every write the original chain's spells made, and letting
  # them react again would do it all a second time. These two only redraw
  # views from current state, so they still run (and coalesce).
  VIEW_SCOPES = [:monitor, :vow].freeze

  def call(user, filter=nil)
    filter = filter.to_s.squish.presence
    target = Finder.newest(user, filter)
    return revert!(target).reply if target

    filter ? %(Nothing matching "#{filter}" to dispel) : "Nothing to dispel"
  rescue Blocked => e
    e.message
  end

  def recast(user)
    dispel = Finder.newest_dispel(user)
    return "Nothing to recast" if dispel.nil?

    recast!(dispel).reply
  rescue Blocked => e
    e.message
  end

  # Walks back one dispel, so what it reverted is in place again. Also what
  # ticking a familiar's dispelled checklist row back on does.
  def recast!(dispel)
    target = dispel.reverts
    result = Walk.new(dispel.user, dispel, title: target.title, recasting: true).call
    Interaction.transaction do
      dispel.update!(dispelled_at: Time.current, dispel_id: result.interaction&.id)
      target.update!(dispelled_at: nil, dispel_id: nil)
    end
    FamiliarSync.recast(target)
    result
  end

  # Raises Blocked when walking the interaction back would reach past it.
  # Several walked together are all checked before any of them starts.
  def check!(interaction, title: interaction.title, recasting: false)
    reason = Dependents.blocking(interaction)
    return if reason.nil?

    raise Blocked, "Couldn't #{recasting ? "recast" : "revert"} #{title}: #{reason}"
  end

  # Walks back one interaction and marks it dispelled. Also what unticking a
  # familiar's checklist row does, so the row and a dispel never disagree.
  def revert!(target)
    result = Walk.new(target.user, target, title: target.title).call
    target.update!(dispelled_at: Time.current, dispel_id: result.interaction&.id)
    FamiliarSync.dispelled(target, result.reply)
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

  def suppressed?(scope)
    reverting? && VIEW_SCOPES.exclude?(scope.to_s.to_sym)
  end
end
