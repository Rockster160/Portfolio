module Familiar
  # Groups something has been SENT to - a hearth sound, a duration ring, an
  # omen, a timer - kept per owner. No chore, ritual or button carries such a
  # group, so without this a hearth could never be pointed at one. A group shows
  # up here because a broadcast was aimed at it, never because code names it.
  module HearthFeedGroups
    module_function

    CACHE = :hearth_feed_groups

    def remember!(user, groups)
      return if user.nil?

      tags = GroupTaggable.normalize(groups)
      known = names(user)
      added = tags.reject { |tag| known.any? { |k| k.casecmp?(tag) } }
      return if added.empty?

      user.crystals.set(CACHE, { groups: known + added })
    end

    def names(user)
      Array(user.crystals.get(CACHE).to_h.with_indifferent_access[:groups])
    end
  end
end
