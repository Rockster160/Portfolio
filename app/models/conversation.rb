# == Schema Information
#
# Table name: conversations
#
#  id                     :bigint           not null, primary key
#  archived               :boolean          default(FALSE), not null
#  familiar_compile_after :datetime
#  familiar_compiled_at   :datetime
#  familiar_expression    :string           default("neutral"), not null
#  familiar_sleep_until   :datetime
#  familiar_theme         :string           default("byte"), not null
#  familiar_topic         :text
#  familiar_topic_at      :datetime
#  last_message_at        :datetime
#  last_read_at           :datetime
#  lore                   :text
#  machine                :integer          default("mini"), not null
#  metadata               :jsonb            not null
#  mode                   :integer          default("claude"), not null
#  name                   :string
#  primary_at             :datetime
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#  user_id                :bigint           not null
#
class Conversation < ApplicationRecord
  # A wildcard group no chore, ritual or button carries: a hearth watching it
  # shows every chore (and only chores; the one-press rituals and buttons
  # belong to the named groups).
  HEARTH_ALL_TAG = "All".freeze

  # Users whose new Familiar threads spin up as a non-default pet. The pet theme is
  # now per-conversation, so these only seed the default at creation — nothing
  # else keys off the id. Everything a theme MEANS (name, voice, icon, colour)
  # lives in Familiar::Themes.
  MOSS_USER_IDS = [58_128].freeze  # Chelsea
  SUKI_USER_IDS = [4].freeze       # Eve

  belongs_to :user

  # Messages this thread OWNS. Deliberately unchanged: it is the creation path,
  # the cascade, and the answer to "whose row is this". Reading a thread goes
  # through `visible_messages` instead, which adds what's been shared in.
  has_many :messages, dependent: :destroy

  # Messages shared INTO this thread — one row living in someone else's
  # conversation, shown here too. Destroying the thread drops the shares, never
  # the messages: they belong to whoever produced them.
  has_many :message_shares, dependent: :destroy
  has_many :shared_messages, through: :message_shares, source: :message

  # Everything this thread shows, owned and shared alike, as ONE relation so it
  # still takes `.chronological`, `.where(id: ...before)` and `.exists?` the way
  # the bare association did. Ordering is by the message's own created_at, so
  # sharing something old drops it into the thread where it happened rather than
  # at the bottom — it is the same event, not a new one.
  #
  # `not_hidden` because SHOWS is what this means: an invocation seed is a real row
  # in the thread that nobody is meant to read, and handing it to a caller named
  # `visible_messages` puts the subtraction on the caller. It is also what makes
  # a page of 50 fifty BUBBLES — a fifth of a busy day is seeds, and counting
  # them shortens every page of scrollback by however many it happened to catch.
  def visible_messages
    shared = MessageShare.where(conversation_id: id).select(:message_id)
    scope  = Message.where(conversation_id: id).or(Message.where(id: shared))
    scope.not_hidden
  end

  enum :mode, { claude: 0, bash: 1, speak: 2, familiar: 3 }

  # Modes that run on a Mac and therefore have a working directory. Familiar runs
  # entirely in Rails and Incantation has no filesystem, so a cwd on either is a
  # value nothing would ever read.
  MAC_MODES = %w[claude bash].freeze

  # Which Mac a thread's turns run on. Decided per THREAD, never per message: a
  # thread's `!` commands and its Claude turns share one cwd and one session, so
  # both have to land on the same machine.
  #
  # The Mini is always on, so Claude work lives there and survives the laptop
  # being shut. A shell thread exists to reach the laptop itself, so it goes
  # there and fails loudly when the laptop is asleep (FamiliarDeliverWorker).
  enum :machine, { mini: 0, laptop: 1 }, prefix: :on

  def self.machine_for(mode)
    mode.to_s == "bash" ? :laptop : :mini
  end

  # A mode change carries the machine with it unless the same save names one,
  # which is how `/machine` moves a thread without changing what it is.
  before_save {
    self.machine = self.class.machine_for(mode) if will_save_change_to_mode? && !machine_changed?
  }

  # Read at the moment a thread is muted or unmuted, either way: muting leaves
  # nothing to count, and unmuting must not hand back everything that arrived
  # while it was quiet as one pile.
  after_update { mark_read! if mute_toggled? }

  def mac?
    MAC_MODES.include?(mode.to_s)
  end

  def cwd
    metadata.to_h["cwd"].presence
  end

  scope :active,  -> { where(archived: false) }
  scope :ordered, -> { order(Arel.sql("last_message_at DESC NULLS LAST, id DESC")) }

  # Threads the familiar:eval task writes into. Visible in the list on purpose
  # — reading the back-and-forth is half the point of running an eval — but
  # never the DEFAULT, since an eval run leaves the eval thread with the newest
  # last_message_at and opening the app into 25 canned scenarios isn't what
  # anyone wants. (The harness only runs locally, so this is a papercut rather
  # than anything reaching real traffic.)
  scope :evals, -> { where("metadata->>'eval' = 'true'") }
  scope :real,  -> { where("metadata->>'eval' IS DISTINCT FROM 'true'") }

  # The thread the wall tablet opens on. /kiosk has no drawer and no composer,
  # so pinning the thread is the only way to say which companion lives out
  # there — everything else about that screen (the character, the name, the
  # palette, the persona it answers in) follows from the thread's own theme.
  scope :kiosk, -> { where("metadata->>'kiosk' = 'true'") }

  # Everything that ISN'T the wall. The complement matters more than the scope
  # itself: a tablet on a table is used constantly and by whoever walks past,
  # so "newest Familiar thread" — how every self-initiated message picks its
  # destination — silently becomes "the wall" the moment somebody taps a
  # ritual on it.
  scope :not_kiosk, -> { where("metadata->>'kiosk' IS DISTINCT FROM 'true'") }

  # A hearth is a wall surface you open at /hearth/:id — a pet watching a group of
  # chores, kept deliberately apart from the chat threads. Its own kind, not a
  # thread that happens to watch groups: the primary thread carries chore_tags
  # too, so the flag is what tells them apart. Flagged ones are listed on the
  # /hearth index and kept OUT of the chat drawer and out of where anything
  # self-initiated lands.
  scope :hearth, -> { where("metadata->>'hearth' = 'true'") }
  scope :not_hearth, -> { where("metadata->>'hearth' IS DISTINCT FROM 'true'") }

  # A hearth its owner has opened up to the household. A shared hearth stays its
  # owner's — its pet, its rituals, the groups it watches, the chores it shows
  # are all the owner's — but a household member can open it and act on it, their
  # tap crediting them while the work runs with the owner's reach. Unshared is
  # the default, so a hearth is private until the owner says otherwise.
  scope :shared, -> { where("metadata->>'shared' = 'true'") }

  # Hearths a user may open: their own, plus the ones a household member has
  # shared. The owner still owns what's on it; the viewer only brings who gets
  # the credit for a press (see FamiliarController#hearth_items_for and the press
  # endpoints). One definition so every surface — the index, a hearth's wall, its
  # live items, its manifest, a ritual run — admits exactly the same set.
  def self.accessible_hearths_for(user)
    own = active.familiar.hearth.where(user_id: user.id)
    return own if user.chore_household_id.nil?

    shared = active.familiar.hearth.shared.where(user_id: user.chore_household_user_ids)
    where(id: own).or(where(id: shared))
  end

  # The hearth a press came from, when it's one `user` may open and it asks who
  # did each chore; nil otherwise.
  def self.asking_hearth_for(user, id)
    return nil if id.blank?

    hearth = accessible_hearths_for(user).find_by(id: id)
    hearth if hearth&.asks_who?
  end

  # THE thread. Everything nobody asked for lands here — the morning briefing, a
  # reminder firing, a lookout tripping, a relay from the other person — rather
  # than in whichever one happens to have been touched most recently.
  #
  # "Most recently active" was never the right answer, only the easy one. It
  # follows the person around: reading a shared thread, tapping a ritual, or an
  # automation posting a receipt all move it, so where tomorrow's briefing turns
  # up depends on what you did last night. This is a choice they make once.
  #
  # A COLUMN rather than a metadata key, unlike the kiosk pin next door. That bag
  # is merged from client-supplied params in FamiliarController#update_conversation,
  # so an invariant kept in it isn't one — an ordinary PATCH could mark three
  # threads at once and walk straight past pin_primary!. The partial unique index
  # behind this column makes two primaries impossible in the DATABASE rather than
  # impossible-if-everybody-uses-the-front-door.
  scope :primary, -> { where.not(primary_at: nil) }

  def eval?
    metadata.is_a?(Hash) && metadata["eval"].to_s == "true"
  end

  def kiosk?
    metadata.is_a?(Hash) && metadata["kiosk"].to_s == "true"
  end

  # Still shown and still filled, but nothing in it asks for attention: no push,
  # and nothing counted as unread. For a thread a job writes into on a schedule,
  # the Daily Audit above all, which is read when it's read.
  def muted?
    metadata.is_a?(Hash) && metadata["muted"].to_s == "true"
  end

  # No push from this thread: the wall tablet, or one they muted.
  def silent?
    kiosk? || muted?
  end

  def mute_toggled?
    before, after = saved_change_to_metadata
    return false if after.nil?

    (before.to_h["muted"].to_s == "true") != (after.to_h["muted"].to_s == "true")
  end

  def hearth?
    metadata.is_a?(Hash) && metadata["hearth"].to_s == "true"
  end

  def shared?
    metadata.is_a?(Hash) && metadata["shared"].to_s == "true"
  end

  # Whether a hearth's pet dreams of its hot chores now and then (see
  # familiar/dream.js). On unless it has been switched off.
  def chore_dreams?
    !(metadata.is_a?(Hash) && metadata["chore_dreams"].to_s == "false")
  end

  # Whether this hearth shows and rings Familiar's timers. Held on the hearth, so
  # one hearth can be quiet while another rings. On unless switched off.
  def timer_alerts?
    !(metadata.is_a?(Hash) && metadata["timer_alerts"].to_s == "false")
  end

  # An "All" hearth with its timers on shows every Familiar timer, not only the
  # ones placed on it or its groups.
  def shows_every_timer?
    timer_alerts? && chore_tags.any? { |tag| tag.casecmp?(HEARTH_ALL_TAG) }
  end

  # The pace of its hot-chore dreams (Familiar::HearthDream), keyed as the metadata
  # it's stored in. A value outside the offered choices reads as the default.
  DREAM_PACE_KEYS = {
    every:      ["dream_minutes", Familiar::HearthDream::EVERY_MINUTES],
    blank:      ["dream_blank_percent", Familiar::HearthDream::BLANK_PERCENT],
    rest:       ["dream_rest_minutes", Familiar::HearthDream::REST_MINUTES],
    quiet_from: ["dream_quiet_from", Familiar::HearthDream::HOURS],
    quiet_to:   ["dream_quiet_to", Familiar::HearthDream::HOURS],
  }.freeze

  def dream_pace
    meta = metadata.to_h
    DREAM_PACE_KEYS.to_h { |name, (key, allowed)|
      value = meta[key]
      [name, value.present? && allowed.include?(value.to_i) ? value.to_i : Familiar::HearthDream::DEFAULTS[name]]
    }
  end

  # A hearth somewhere everybody walks past: a chore pressed on it is done by
  # nobody yet, and the owner is asked who it was (see ChoreWhoDidIt). Off
  # unless switched on - a personal hearth credits whoever is signed in.
  def asks_who?
    metadata.is_a?(Hash) && metadata["ask_who"].to_s == "true"
  end

  # The person who uses this hearth, so a press on it is done BY them whoever's
  # account it's signed in to. Nil when it's set to whoever's signed in, or to
  # someone no longer in the owner's household.
  def doer
    id = metadata.to_h["doer_id"].to_i
    return nil if asks_who? || id.zero? || user.chore_household_user_ids.exclude?(id)

    User.find_by(id: id)
  end

  # When the hearth's pet was last tapped, which puts away whatever dream it was
  # showing until something brings one up again: the next draw, or a dream
  # raised after it (see Familiar::Pat).
  def dream_dismissed_at
    Time.zone.parse(metadata.to_h["dream_dismissed_at"].to_s)
  rescue ArgumentError
    nil
  end

  def primary?
    primary_at.present?
  end

  # Which group of chores this thread's hearth is responsible for, by tag.
  #
  # On the thread rather than on the URL so that a hearth opened on a phone and
  # on the tablet is the SAME hearth - change what it watches in one place and
  # both follow. In the metadata bag like the kiosk pin, and for the same
  # reason: it is a preference about one thread, not an invariant across them,
  # so an ordinary PATCH setting it is the front door rather than a way round
  # one.
  # Which GROUPS this thread's hearth watches. Several, matched as "any": a chore,
  # ritual or credit button in ANY of these groups appears on the hearth. Reads
  # the legacy single `chore_tag` key too, so a hearth set before groups went plural
  # keeps watching what it did until it is changed.
  def chore_tags
    return [] unless metadata.is_a?(Hash)

    raw = metadata["chore_tags"]
    raw = metadata["chore_tag"] if raw.nil?
    GroupTaggable.normalize(raw)
  end

  def chore_tags=(values)
    tags = GroupTaggable.normalize(values)
    base = metadata.to_h.except("chore_tag") # retire the legacy single-tag key
    self.metadata = (tags.present? ? base.merge("chore_tags" => tags) : base.except("chore_tags"))
  end

  # The hearth's REAL groups - everything it watches but the "All" wildcard. What
  # a chore or button made for this hearth is filed under so that it shows here.
  def named_hearth_groups
    chore_tags.reject { |tag| tag.casecmp?(HEARTH_ALL_TAG) }
  end

  # Chores pinned to this hearth, in the order they show: on it whatever groups
  # it watches and whatever the schedule says, the way the Dailies list keeps a
  # chore on Today. Only ever chores the owner can see.
  def pinned_chore_ids
    return [] unless metadata.is_a?(Hash)

    Array(metadata["pinned_chore_ids"]).map(&:to_i).uniq.select(&:positive?)
  end

  def pinned_chore_ids=(ids)
    allowed = user.accessible_chores.where(id: ids).pluck(:id).to_set
    kept = Array(ids).map(&:to_i).uniq.select { |id| allowed.include?(id) }
    base = metadata.to_h
    self.metadata = kept.any? ? base.merge("pinned_chore_ids" => kept) : base.except("pinned_chore_ids")
  end

  def pin_chore!(chore)
    self.pinned_chore_ids = (pinned_chore_ids | [chore.id])
    save!
    broadcast_changed!
  end

  def unpin_chore!(chore)
    self.pinned_chore_ids = (pinned_chore_ids - [chore.id])
    save!
    broadcast_changed!
  end

  # Tell the owner's open screens this thread changed, so a hearth on the wall
  # follows a setting changed from a phone (or by its Familiar) without a reload.
  def broadcast_changed!
    MonitorChannel.broadcast_to(user, {
      id:      :familiar,
      channel: :familiar,
      data:    { kind: :conversation, event: :updated, conversation: as_wire },
    })
  end

  # A search (the chores page's syntax) for what this hearth keeps OFF, whatever
  # it watches: a chore it matches stays off even when a watched group (or
  # "All") would bring it. See Chore.hearth_hidden.
  def hidden_chore_filter
    metadata.is_a?(Hash) ? metadata["hidden_chore_filter"].to_s : ""
  end

  def hidden_chore_filter=(value)
    filter = value.to_s.strip
    base = metadata.to_h
    self.metadata = (filter.present? ? base.merge("hidden_chore_filter" => filter) : base.except("hidden_chore_filter"))
  end

  # The first group this hearth watches, or nil — for callers that still think of
  # a hearth as watching one.
  def chore_tag
    chore_tags.first
  end

  # Move the wall to this thread. Exclusive by construction: "which one is out
  # there" is a single fact, and leaving two pinned would make what the tablet
  # opens on depend on row order.
  def self.pin_kiosk!(conversation)
    transaction {
      conversation.user.conversations.kiosk.where.not(id: conversation.id).find_each { |other|
        other.update!(metadata: other.metadata.except("kiosk"))
      }
      conversation.update!(metadata: conversation.metadata.merge("kiosk" => true))
    }
    conversation
  end

  # Make this the primary one. Exclusive by construction, like the kiosk pin and
  # for the same reason: "which thread do I actually read" is a single fact, and
  # leaving two marked would make where a briefing lands depend on row order.
  #
  # There is deliberately no unset. Nothing NOT being primary is not a state
  # anyone wants — self-initiated messages have to go somewhere, so clearing the
  # flag would only hand the choice back to whatever heuristic replaced it.
  # Choosing a different one is how you change your mind.
  # Clear THEN set, in that order and in one transaction: the partial unique
  # index refuses a second primary, so setting first would fail on its own
  # constraint rather than replacing anything.
  def self.pin_primary!(conversation)
    transaction {
      conversation.user.conversations.primary.where.not(id: conversation.id).update_all(primary_at: nil)
      conversation.update!(primary_at: Time.current)
    }
    conversation
  end

  # Which Familiar thread is the primary one, chosen or not.
  #
  # The default is their FIRST familiar thread — oldest id, not newest activity —
  # and that ordering is the whole point: it can't drift. Somebody who never
  # opens this setting gets the same thread forever, which is what makes the
  # marked one a decision rather than a race.
  #
  # The wall tablet and eval threads are out on the way in. Both are "active"
  # without anyone personally reading them: the wall is a screen in a room, so a
  # briefing delivered there is read by whoever is standing in the kitchen, and
  # a `bx rails familiar:eval` run leaves 25 canned scenarios looking like the liveliest
  # thread on the account.
  def self.primary_for(user)
    primary_among(user.conversations.active.familiar.ordered.to_a)
  end

  # The rule itself, over rows that are already in hand.
  #
  # Split out because the answer is wanted in two places with very different
  # costs: `for_self_initiated` has nothing loaded, and the conversations index
  # has the whole list sitting in front of it — asking the database again there
  # is a round trip for data already on the page.
  #
  # Takes the FULL list and filters here rather than expecting a pre-narrowed
  # one, so a caller can't get the eligibility half wrong while getting the
  # ordering half right.
  def self.primary_among(conversations)
    eligible = conversations.select { |c| c.familiar? && !c.archived? && !c.kiosk? && !c.hearth? && !c.eval? }

    eligible.find(&:primary?) || eligible.min_by(&:id)
  end

  # Where a message NOBODY ASKED FOR goes: the morning briefing, a reminder
  # firing, a lookout tripping, a relay from the other person, a chore's summons.
  #
  # Falls back to a thread `primary_for` excluded when it's the only one there
  # is, because a briefing on the wall still beats a briefing nowhere. That
  # fallback is safe precisely because the push is suppressed independently —
  # see MessageNotifier — so the worst case is that it shows up silently rather
  # than not at all.
  def self.for_self_initiated(user)
    # ONE query, and `ordered` is what makes the fallback free — the rows come
    # back newest-first already, so `.first` is the old "newest live thread"
    # answer with no second round trip.
    all = user.conversations.active.familiar.not_hearth.ordered.to_a

    primary_among(all) || all.first
  end

  # Set by any caller that let a person CHOOSE the pet — today that's the
  # new-conversation form. Every other caller stays silent and gets the
  # account's default seeded below.
  #
  # A flag rather than dirty-tracking, because `familiar_theme` carries a column
  # default of "byte": someone on a Suki account deliberately picking Byte
  # assigns a value identical to the default, so `familiar_theme_changed?` is
  # false and their choice is indistinguishable from not having made one.
  attr_accessor :theme_chosen

  # A new Familiar thread inherits its owner's default pet; the theme then lives on
  # the row and can diverge per conversation. Only familiar convos carry a pet.
  before_create { self.familiar_theme = self.class.default_theme_for(user) if familiar? && !theme_chosen }

  # Their FIRST familiar thread claims primary, once, here.
  #
  # `primary_among` would answer the same thing without this — an unmarked
  # account resolves to its oldest thread anyway — but writing it down is what
  # makes the answer a single indexed lookup instead of a scan-and-sort, and it
  # makes `as_wire[:primary]` truthful about the thread that actually holds it.
  # Set at the one moment it can change, rather than re-derived on every read.
  after_create :claim_primary_if_first

  # Single source of truth for which pet a user's new Familiar threads spin up as.
  def self.default_theme_for(user)
    case user&.id
    when *MOSS_USER_IDS then :moss
    when *SUKI_USER_IDS then :suki
    else :byte
    end
  end

  # Display name ("Byte"/"Moss"/"Suki") for a theme string.
  def self.display_name_for(theme)
    Familiar::Themes.name_for(theme)
  end

  # Return the user's default conversation, creating one on first access.
  # Fallback used when a message arrives without an explicit conversation
  # (legacy webhook payloads, misconfigured CLI, etc.).
  def self.default_for(user)
    user.conversations.active.real.not_hearth.ordered.first ||
      user.conversations.create!(name: :Byte, mode: :claude)
  end

  # Display name for the pet on a Familiar thread ("Byte"/"Moss"/"Suki"), from this
  # conversation's own theme.
  def familiar_name
    self.class.display_name_for(familiar_theme)
  end

  # Messages that landed after the last time this thread was looked at.
  #
  # Server-side because it's the only place that can answer it. The count used
  # to live in the page, which meant a reload wiped it and — worse — anything
  # that arrived while the app was closed was never counted at all, since
  # counting only happened in response to a live broadcast.
  def unread_count
    return 0 if muted? || last_read_at.nil?

    messages.readable.where("messages.created_at > ?", last_read_at).count
  end

  # Opening a thread IS reading it.
  #
  # `update_columns` rather than `update!`: this fires on every conversation
  # switch, it touches one column nothing validates, and going through
  # callbacks would bump `updated_at` and shuffle the drawer ordering on a
  # plain read.
  def mark_read!(at=Time.current)
    return if last_read_at && last_read_at >= at

    update_columns(last_read_at: at)
  end

  # Everything waiting for this person, across every thread they can see. What
  # the iOS home-screen badge shows, and what rides on the push so the badge is
  # still right when the app has been closed for hours.
  #
  # The wall is left out. A number on the phone's home screen says "something
  # is waiting for you", and a ritual somebody tapped on the tablet in the
  # kitchen is not waiting for anyone — it already happened, in front of them.
  # The per-thread count in the drawer still shows it, so nothing is hidden;
  # it just doesn't follow anyone out of the house.
  def self.unread_total_for(user)
    where(user_id: user.id, archived: false).not_kiosk.sum(&:unread_count)
  end

  def as_wire
    {
      id:                  id,
      name:                display_name,
      mode:                mode,
      machine:             machine,
      archived:            archived,
      unread_count:        unread_count,
      last_message_at:     last_message_at&.iso8601(3),
      created_at:          created_at.iso8601(3),
      metadata:            metadata,
      # The EXPLICIT flag only. Whether an unmarked thread is primary by default
      # depends on its siblings, which one row can't answer — `primary_id` on the
      # conversations index is the resolved one, so the rule lives in exactly one
      # place (see primary_for).
      primary:             primary?,
      familiar_theme:      familiar_theme,
      # The pet's name travels with the thread so the client never has to carry
      # its own copy of the theme table — switching threads repaints the title
      # and the sleeping chip off this.
      familiar_name:       familiar_name,
      familiar_expression: familiar_expression,
    }
  end

  def display_name
    name.presence || default_display_name
  end

  def touch_activity(time=Time.current)
    return if last_message_at && last_message_at >= time

    update_columns(last_message_at: time, updated_at: time)
  end

  private

  # Only when there is nothing to displace: this claims an EMPTY slot and never
  # takes it off another thread. Choosing one is a deliberate act, and a new
  # thread appearing must not quietly redirect somebody's morning briefing.
  #
  # The unique index is the real arbiter, so two threads created at the same
  # instant for a fresh account can't both win — the loser just doesn't get the
  # flag, and `primary_among` still answers correctly from the oldest id.
  # Deliberately not fatal: failing to claim a default is never a reason to
  # refuse someone a conversation. The savepoint is what makes it so: a failed
  # statement aborts the whole surrounding transaction, the create included,
  # unless it is rolled back to a point inside it.
  def claim_primary_if_first
    return unless familiar?
    return if user.conversations.primary.exists?

    self.class.transaction(requires_new: true) { update_columns(primary_at: Time.current) }
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::StatementInvalid => e
    Rails.logger.info("[Conversation] primary already claimed for user=#{user_id}: #{e.class}")
  end

  def default_display_name
    case mode.to_sym
    when :bash then "Terminal"
    when :speak then "Incantation"
    when :familiar then familiar_name
    else "Byte"
    end
  end
end
