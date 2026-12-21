# Every flag a role can hand out. A flag exists because code checks it, so the
# list lives here beside that code rather than in the database: a role can only
# ever hold names from this list, and a name dropped from it stops counting the
# next time anyone's flags are refreshed.
#
# Reading a flag never queries: each person's flags are written onto their own
# row (`users.feature_flags`) whenever a role or a role assignment changes, so
# `user.feature?(:invoke)` is an array lookup on a column already loaded.
module FeatureFlag
  # `info` is the note behind the ⓘ on the roles page.
  FLAGS = {
    invoke: {
      label: "Invoke",
      info:  "Agenda items that invoke an Arcana scope or speak a command when they come due.",
    },
    travel: {
      label: "Travel",
      info:  "How early to arrive at an event, how they're getting there, and the address to navigate to.",
    },
  }.freeze

  NAMES = FLAGS.keys.map(&:to_s).freeze

  module_function

  def valid?(flag) = NAMES.include?(flag.to_s)

  def label(flag) = FLAGS.dig(flag.to_sym, :label)

  def info(flag) = FLAGS.dig(flag.to_sym, :info)

  # What a guest holds. Cached because a signed-out visitor has no row to carry
  # it; FeatureRole clears it on every change.
  def guest_flags
    Rails.cache.fetch(GUEST_CACHE_KEY) { flags_of(::FeatureRole.given_to_guests) }
  end

  GUEST_CACHE_KEY = :"feature_flags/guests"

  def flags_of(roles)
    roles.pluck(:flags).flatten.uniq.sort & NAMES
  end

  # Holding several roles is holding everything any of them grants. A guest
  # also holds every role given to guests.
  def flags_for(user)
    roles = ::FeatureRole.where(
      id: ::UserFeatureRole.where(user_id: user.id).select(:feature_role_id),
    )
    roles = roles.or(::FeatureRole.given_to_guests) if user.guest?
    flags_of(roles)
  end

  # Brings everyone a role change reaches up to date. Guests holding no role of
  # their own all share one answer, so they take it in a single statement.
  def refresh!(user_ids: [], guests: false)
    Rails.cache.delete(GUEST_CACHE_KEY)
    ::User.where(id: user_ids).find_each(&:refresh_feature_flags!)
    return unless guests

    flags = guest_flags
    plain_guests = ::User.guest.where.not(id: ::UserFeatureRole.select(:user_id))
    stale = plain_guests.where.not("feature_flags = ?::jsonb", flags.to_json)
    stale.update_all(feature_flags: flags) # rubocop:disable Rails/SkipsModelValidations
    ::User.guest.where(id: ::UserFeatureRole.select(:user_id)).find_each(&:refresh_feature_flags!)
  end
end
