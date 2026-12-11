# A truthy check that a scheduled thing carries and answers at FIRE time.
#
# "Charge the village car if the chore isn't done yet" used to be three
# reminders an hour apart whose `if` was decorative: a FamiliarReminder renders its
# body and posts it, so the condition was a sentence the person read rather than
# anything the app evaluated. All three arrived whether or not the car got
# charged.
#
# Two kinds, and neither knows anything about chores:
#
#   SEARCH — does anything match, in the breaker syntax the whole app already
#   searches with (`Tokenizing::Node` -> `ApplicationRecord#query_by_node`):
#
#     { kind: :search, find: :action_events, query: 'name:"Workout" is:today',
#       expect: :missing }
#
#   ARCANA — cast one of their own sigils and read what it says. Anything
#   they can wire, they can gate a schedule on: a sensor, a device, an API, a
#   calculation:
#
#     { kind: :arcana, spell: "Is The Car Plugged In", expect: :truthy }
#
#   LOCATION — where the person is, right now:
#
#     { kind: :location, place: "home", expect: :away }
#
#   That one is for requests like "If I'm not home by 12:50, set Whisper
#   Quiet for an hour." Without it the familiar sets the 12:50 part and reports that no
#   home-away check is wired — and an unconditional version of a conditional
#   request is a different request. It COULD have been written as an `arcana`
#   condition, and that is the tell that it should not have to be: a phone
#   position is not a bespoke automation, it is a fact the app already keeps.
#
#   DEVICE — what a Home Assistant device last reported, off the state cache
#   (Familiar::DeviceStates), for the same reason. Whether the garage is open is
#   already known; asking a sigil to find out is ceremony:
#
#     { kind: :device, device: "Garage Door", state: "open", expect: :is }
#
#   TIME — whether it's inside a window of their day, so a condition can say
#   "after 10pm" or "on weekdays" about a thing that fires on an event:
#
#     { kind: :time, after: "22:00", before: "06:00", days: "weekdays" }
#
#   PRESS - which press of a button started this run, so one button can do
#   one thing on a tap and another on a hold. Only a run a button started has
#   a press to ask about, so the caller hands it in (`met?(press:)`) and
#   anything else raises rather than reading as a no:
#
#     { kind: :press, press: "hold", expect: :is }
#
# And two that hold the others, so one rule can say all of it at once - "if
# the garage is open, it's after ten and I'm not home":
#
#   { kind: :all, of: [<condition>, <condition>, ...] }
#   { kind: :any, of: [...] }
#
# `expect` is the polarity and both directions of each are real: skip the nudge
# once the thing is DONE (`missing`), or hold it until it HAS happened
# (`found`); fire while a sensor says yes (`truthy`), or while it says no.
#
# Three things this deliberately does NOT do:
#
#   * It doesn't call `Model.query`. That scope is documented as dropping the
#     current relation - "This will lose user filtering!!!" - so a condition
#     built on it would answer about the whole database. It follows
#     ChoresController#safe_query instead: build the SQL fragment from the
#     breaker, then apply it to a base scope this file controls, which is where
#     the joins and the ownership live.
#   * It doesn't accept an arbitrary model name. `SETS` is a whitelist, and each
#     entry supplies its own base scope, because "which rows can this person ask
#     about" is not a question the search syntax can answer.
#   * It doesn't store a resolved spell id for the Arcana kind. The name re-resolves
#     on every run, the same way a ritual step and a reminder `command` do, so
#     renaming a spell degrades to an unanswerable condition rather than quietly
#     running the nearest thing to it.
module ScheduleCondition
  # `near?` / `distance`, for the location kind. DistanceHelper is a plain
  # module of instance methods - AddressBook and Lookout include it,
  # LocationCache extends it - so there is no `DistanceHelper.near?` to call.
  extend DistanceHelper

  module_function

  # What a condition may search, and the rows it may search within.
  #
  # Household rather than user for anything chore-shaped: a chore the house
  # shares is done when ANYONE does it, so "is it done yet" scoped to one person
  # would nag whoever didn't happen to be the one who did it. Falls back to the
  # person's own rows when they're in no household, since an empty
  # `chore_household_id` would otherwise match every householdless row.
  SETS = {
    action_events:     ->(user) { ActionEvent.where(user_id: user.id) },
    # A SUBQUERY rather than a join, and that's load-bearing. The fragment is
    # built against `AgendaItem.unscoped`, so its free-text half says bare
    # `name` — and `agendas` has a `name` column too, so joining the base scope
    # makes every plain query ambiguous in SQL. Only join here when the search
    # terms actually reach across (chore_completions, below, whose `name:` IS
    # `chores.name`).
    agenda_items:      ->(user) { AgendaItem.where(agenda_id: Agenda.where(user_id: user.id).select(:id)) },
    chore_completions: ->(user) {
      base = ChoreCompletion.joins(:chore)
      household = user.chore_household_id
      household ? base.where(chores: { chore_household_id: household }) : base.where(user_id: user.id)
    },
    chores:            ->(user) {
      household = user.chore_household_id
      household ? Chore.where(chore_household_id: household) : Chore.where(created_by_user_id: user.id)
    },
    emails:            ->(user) { Email.where(user_id: user.id) },
    contacts:          ->(user) { Contact.where(user_id: user.id) },
    boxes:             ->(user) { Box.where(user_id: user.id) },
  }.freeze

  KINDS   = %i[search arcana location device time press all any].freeze
  EXPECTS = {
    search:   %i[found missing],
    arcana:   %i[truthy falsy],
    location: %i[at away],
    device:   %i[is is_not],
    time:     %i[inside outside],
    press:    %i[is is_not],
    all:      %i[met],
    any:      %i[met],
  }.freeze

  # The kinds that hold other conditions rather than asking anything.
  GROUPS = %i[all any].freeze

  # How deep a group may nest. Nobody says a rule with three levels of
  # brackets in it, so a deeper one is a malformed payload, not a request.
  MAX_DEPTH = 3

  # How close counts as being there. `DistanceHelper`'s own default is 0.001°
  # (~110m), which is the radius LocationCache and TravelResolver already treat
  # as "at the house" - so "am I home" answers the same way here as it does
  # everywhere else in the app rather than drawing a second, private boundary.
  AT_PLACE_THRESHOLD = 0.001

  # What a sigil has to come back with to count as NO. Everything else,
  # including a number, a name or a sentence, is yes.
  #
  # Blank is false because a sigil that returns nothing has reported nothing, and
  # "no answer" must never read as "yes, go ahead" - that's the direction that
  # fires things nobody asked for.
  FALSY = ["", "false", "0", "no", "nil", "null", "off", "none", "unknown"].freeze

  def sets  = SETS.keys
  def kinds = KINDS

  # No condition is not a failed condition. Everything that has never carried
  # one has to keep firing exactly as it did.
  def present?(condition)
    normalize(condition).present?
  end

  # True when the thing should go ahead.
  #
  # Raises rather than guessing: an unknown set, a missing query, a sigil that
  # doesn't resolve are all authoring mistakes, and a condition that silently
  # reads as "yes" is a schedule that fires forever while looking like it's
  # being checked. Callers decide what an unanswerable check means for them -
  # see ReminderFirer, which fires anyway and says so.
  #
  # Evaluated inside the person's own timezone, because a relative window is a
  # question about their day. `is:today` resolves through ChoreDay, which reads
  # `Time.zone` when it isn't handed a user - and a query-syntax scope is called
  # as `search_scope.send(:is_search, value)`, so there is nowhere to hand it
  # one. The app sets no `config.time_zone`, so without this the boundary lands
  # on UTC's 4am and a chore ticked off at 11pm belongs to tomorrow.
  #
  # `press` is the press that started this run ("single", "hold"), for the
  # press kind; nil when nothing was pressed.
  def met?(condition, user:, press: nil)
    data = normalize(condition)
    return true if data.blank?

    user.timezone { answer(data, user, press) }
  end

  def answer(data, user, press=nil)
    case data[:kind]
    when :search
      exists = matches(data, user).exists?
      data[:expect] == :missing ? !exists : exists
    when :arcana
      truthy = truthy?(ran(data, user))
      data[:expect] == :falsy ? !truthy : truthy
    when :location
      here = at_place?(data[:place], user)
      data[:expect] == :away ? !here : here
    when :device
      same = Device.same?(Device.state(data[:device], user), data[:state])
      data[:expect] == :is_not ? !same : same
    when :time
      inside = TimeWindow.inside?(data, Time.current.in_time_zone(user.timezone))
      data[:expect] == :outside ? !inside : inside
    when :press then Press.answer(data, press)
    when :all, :any
      Group.answer(data) { |part| answer(part, user, press) }
    end
  end

  # ---- the search kind -----------------------------------------------------

  # The matching rows themselves, for anything that wants to say WHY.
  def matches(data, user)
    scope = SETS.fetch(data[:find]).call(user)
    node  = ::Tokenizing::Node.parse(data[:query])
    sql   = scope.klass.unscoped.query_by_node(node).stripped_sql
    raise "condition query #{data[:query].inspect} matched nothing parseable" if sql.blank?

    scope.where(sql)
  end

  # ---- the arcana kind --------------------------------------------------------

  # Casts the sigil and returns whatever it said, as a string.
  #
  # Same resolution `cast_sigil` uses, so a condition can only name a
  # sigil the person has actually shared with the familiar - a schedule is not a
  # back door to every spell on the account.
  def ran(data, user)
    spell = resolve_spell(data[:spell], user)
    args = (data[:args] || {}).transform_keys(&:to_s)
    # Signature order, not key order - `condition` is a jsonb column and comes
    # back sorted by key length. Same reasoning as cast_sigil.
    input = args.empty? ? {} : args.merge("params" => spell.sigil_params(args))

    casting = spell.execute(input, auth: :familiar, auth_id: user.id, invoked_scope: "familiar")
    casting.respond_to?(:result) ? casting.result.to_s : ""
  end

  def resolve_spell(name, user)
    wanted = name.to_s.downcase.strip
    scope  = user.accessible_spells.familiar_visible.sigils
    found = scope.detect { |t| t.name.downcase == wanted }
    found ||= scope.detect { |t| t.name.downcase.start_with?(wanted) }
    found ||= scope.detect { |t| t.name.downcase.include?(wanted) }
    raise "no sigil matches #{name.inspect}" if found.nil?

    found
  end

  def truthy?(result)
    FALSY.exclude?(result.to_s.strip.downcase)
  end

  # ---- the location kind ---------------------------------------------------

  # Raises on all three ways of not knowing, and that is the point: a position
  # nobody has reported, a place with no address on it, and somebody other than
  # the owner are each an UNANSWERED question, not a "no". Reading any of them
  # as "not there" would make "if I am not home, do X" fire hardest exactly when
  # the app has no idea - and the caller already has a documented answer for an
  # unanswerable condition (ReminderFirer fires and says so).
  def at_place?(place, user)
    raise "only the owner's position is tracked" unless user.me?

    here = ::LocationCache.last_coord
    raise "no position has been reported yet" if here.blank?

    validate_place!({ place: place }, user)
    near_place?(here, place, user)
  end

  # Is this coordinate at that place? Public because `check_location` asks the
  # same question about a position it is already holding.
  #
  # FALSE for a place that resolves to nothing, which is why every caller runs
  # `validate_place!` first: "no" and "no idea" are different answers and this
  # one cannot tell them apart.
  def near_place?(coord, place, user)
    there = place_coord(place, user)
    return false if there.blank? || coord.blank?

    near?(coord.map(&:to_f), there.map(&:to_f), AT_PLACE_THRESHOLD)
  end

  # The half of a location check that can be wrong FOREVER: whether the place
  # resolves at all. Both scheduling talents validate a condition on the way in
  # and neither may run this kind - that needs a position the phone may not
  # have reported yet - so this is what they call instead.
  def validate_place!(condition, user)
    place = condition[:place]
    raise "nowhere called #{place.inspect} has an address on it" if place_coord(place, user).blank?
  end

  # "home" is the one name that must always work, and it is the one the address
  # book already answers directly. Everything else goes through `match_contact`,
  # which is what resolves "<name>'s", "<name>'s place" and a bare possessive
  # onto the one contact - the same cascade `remind_when` uses to place a travel
  # watch, so a condition and a watch agree about where somewhere is.
  def place_coord(place, user)
    book = user.address_book
    return book.home&.loc if place.to_s.strip.downcase == "home"

    book.match_contact(place.to_s)&.primary_address&.loc
  end

  # ---- storing + explaining ------------------------------------------------

  # Storable form: symbol keys, validated, or nil for "no condition".
  #
  # Runs on the way IN as well as on the way out, so a condition that can never
  # be evaluated is refused while the person is still in the conversation rather
  # than at 9pm three weeks later.
  def normalize(condition, depth=0)
    data = (condition.presence || {}).to_h.symbolize_keys
    # A location condition is the one kind whose whole payload is optional -
    # `place` defaults to home - so it is the only one that has to be recognised
    # by its `kind` alone. Every other caller leaves `kind` out and lets it be
    # inferred, which is why this can't simply ask whether `kind` is set.
    return nil if data.values_at(*SIGNAL_KEYS).all?(&:blank?) && data[:kind].to_s != "location"

    kind = (data[:kind].presence || inferred_kind(data)).to_s.to_sym
    raise "no condition kind called #{kind.inspect} (have: #{KINDS.join(", ")})" unless KINDS.include?(kind)
    return normalize_group(kind, data, depth) if GROUPS.include?(kind)

    send(:"normalize_#{kind}", data).merge(kind: kind, expect: expect_for(kind, data))
  end

  # The keys that say a condition is there at all.
  SIGNAL_KEYS = %i[find query spell place device state after before days press of].freeze

  # Which kind a row is when it doesn't say. The model writes these as plain
  # objects - `{device:, state:}`, `{after: "22:00"}` - and naming the kind on
  # every one is ceremony the keys already settle.
  def inferred_kind(data)
    return :all if data[:of].present?
    return :press if data[:press].present?
    return :device if data[:device].present?
    return :time if data.values_at(:after, :before, :days).any?(&:present?)
    return :location if data[:place].present? && data[:find].blank?
    return :arcana if data[:spell].present?

    :search
  end

  # A group of one is that one condition, and an empty group is no condition,
  # so a rule only ever stores the shape it actually needs.
  def normalize_group(kind, data, depth)
    raise "conditions nest at most #{MAX_DEPTH} deep" if depth >= MAX_DEPTH

    parts = Array.wrap(data[:of]).filter_map { |part| normalize(part, depth + 1) }
    return nil if parts.empty?
    return parts.first if parts.one?

    { kind: kind, of: parts, expect: :met }
  end

  # Several conditions as one - see ScheduleCondition::Group.
  def from_rows(rows, match: :all, also: nil)
    Group.from_rows(rows, match: match, also: also)
  end

  # The half of a condition that can be checked while the person is still
  # here. Each kind is asked the question that can be wrong FOREVER, never the
  # one that only has an answer later:
  #
  # * a search runs, because a query that blows up in SQL or needed quoting
  #   is wrong now and will still be wrong at 9pm.
  # * a spell resolves but is not called - asking a sigil isn't free,
  #   and a reminder for next Tuesday would fire it today to prove it can.
  # * a place resolves but isn't checked - the phone may not have reported a
  #   position yet, and that's no argument against Tuesday's reminder.
  # * a device has to be one that reports in. Its current state is beside
  #   the point; the name being wrong is not.
  # * a time window was already proven readable by normalize.
  # * a press is refused outright unless the caller runs from a button
  #   (`presses: true`), since nothing else will ever have one to answer it.
  def validate!(condition, user, presses: false)
    data = normalize(condition)
    return if data.nil?

    case data[:kind]
    when :search then met?(data, user: user)
    when :arcana then resolve_spell(data[:spell], user)
    when :location then validate_place!(data, user)
    when :device
      Device.state(data[:device], user)
    when :press then Press.validate!(presses)
    when :all, :any then data[:of].each { |part| validate!(part, user, presses: presses) }
    end
    data
  end

  def expect_for(kind, data)
    allowed = EXPECTS.fetch(kind)
    given   = (data[:expect].presence || allowed.first).to_s.to_sym
    raise "a #{kind} condition expects #{allowed.join(" or ")}, not #{given.inspect}" unless allowed.include?(given)

    given
  end

  def normalize_search(data)
    find = data[:find].to_s.to_sym
    raise "no condition set called #{find.inspect} (have: #{sets.join(", ")})" unless SETS.key?(find)
    raise "a condition needs a query to search #{find} with" if data[:query].blank?

    { find: find, query: data[:query].to_s.strip }
  end

  def normalize_arcana(data)
    raise "an arcana condition needs the name of a sigil to cast" if data[:spell].blank?

    { spell: data[:spell].to_s.strip, args: (data[:args].presence || {}).to_h }
  end

  # Defaults to home, because it is the place nearly every one of these is
  # about and the one nobody says out loud - "if I'm not back by 12:50" names
  # no place at all.
  def normalize_location(data)
    { place: data[:place].to_s.strip.presence || "home" }
  end

  def normalize_device(data)
    Device.normalize(data)
  end

  def normalize_time(data)
    TimeWindow.normalize(data)
  end

  def normalize_press(data) = Press.normalize(data)

  # One line for a person: what this is waiting on, in the order they'd say it.
  def describe(condition)
    data = normalize(condition)
    return nil if data.blank?

    "only if #{clause(data)}"
  rescue StandardError => e
    "condition unreadable (#{e.message})"
  end

  def clause(data)
    case data[:kind]
    when :search
      "#{data[:expect] == :missing ? "no" : "any"} #{data[:find].to_s.humanize.downcase} match `#{data[:query]}`"
    when :arcana
      "**#{data[:spell]}** comes back #{data[:expect] == :falsy ? "false" : "true"}"
    when :location
      "you're #{data[:expect] == :away ? "not at" : "at"} #{data[:place]}"
    when :device
      "#{data[:device]} is #{"not " if data[:expect] == :is_not}#{data[:state]}"
    when :time
      "it's #{"not " if data[:expect] == :outside}#{TimeWindow.phrase(data)}"
    when :press then Press.phrase(data)
    when :all, :any
      data[:of].map { |part| clause(part) }.to_sentence(
        two_words_connector: data[:kind] == :all ? " and " : " or ",
        last_word_connector: data[:kind] == :all ? ", and " : ", or ",
      )
    end
  end

  # A skip is invisible by design - nothing is posted, which is the point - and
  # invisible is exactly how a condition that's quietly wrong stays wrong. So a
  # skipped fire leaves the same small pill any other talent leaves, with what was
  # checked on it.
  #
  # Deliberately NOT a message: `familiar_activity` is dropped by both the unread
  # count and the push path, so a chip explains a silence without breaking it.
  def announce_skip!(user:, conversation:, condition:, subject:)
    return if conversation.nil?

    Familiar::ActivityChip.post!(
      conversation: conversation,
      user:         user,
      talent_name:  :schedule_condition,
      ok:           false,
      body:         "Skipped **#{subject}**",
      detail:       describe(condition),
      payload:      normalize(condition).to_h.transform_keys(&:to_s),
    )
  rescue StandardError => e
    Rails.logger.warn("[ScheduleCondition] skip chip failed: #{e.class}: #{e.message}")
    nil
  end
end
