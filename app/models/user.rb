# == Schema Information
#
# Table name: users
#
#  id                   :integer          not null, primary key
#  app_installs         :jsonb            not null
#  chore_notify_prefs   :jsonb            not null
#  dark_mode            :boolean
#  email                :string
#  familiar_features    :jsonb            not null
#  familiar_prefs       :jsonb            not null
#  feature_flags        :jsonb            not null
#  hot_link_pages       :jsonb            not null
#  hot_link_places      :jsonb            not null
#  hot_links            :jsonb            not null
#  household_box_access :integer          default("editor"), not null
#  invitation_token     :string
#  nickname             :string
#  password_digest      :string
#  phone                :string
#  role                 :integer          default("standard")
#  timezone             :string
#  username             :string
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  chore_household_id   :bigint
#

# Should have `invited_at` and `invited_by`
# Ensure Username starts with a letter
class User < ApplicationRecord
  include Dispellable

  # Only the hot links are the person's to dispel; the rest of the account is not.
  dispellable(
    label: ->(user) { user.saved_change_to_nickname? ? "nickname" : "hot links" },
    only:  [:hot_links, :hot_link_places, :hot_link_pages, :nickname],
  )

  attr_accessor :should_require_current_password, :current_password

  has_many :api_keys, dependent: :destroy
  has_many :recording_skips, dependent: :destroy
  has_many :job_transcripts, dependent: :destroy
  has_many :voice_note_audios, dependent: :destroy
  has_many :model_prints, dependent: :destroy
  has_many :bowling_leagues, dependent: :destroy
  has_many :climbs, dependent: :destroy
  has_many :device_login_tokens, dependent: :delete_all
  has_many :folders, dependent: :destroy
  has_many :pages, dependent: :destroy
  has_many :shared_pages, dependent: :destroy
  has_many :accessible_shared_pages, through: :shared_pages, source: :page
  has_many :contacts, dependent: :destroy
  has_many :friends, through: :contacts
  has_many :addresses, dependent: :destroy
  has_many :user_lists, dependent: :destroy
  has_many :recipes, dependent: :destroy
  has_many :recipe_favorites, class_name: "RecipeFavorite", foreign_key: :favorited_by_id
  has_many :favorited_recipes, through: :recipe_favorites, source: :favorited_by
  has_many :recipe_shares, class_name: "RecipeShare", foreign_key: :shared_to_id
  has_many :shared_recipes, through: :recipe_shares, source: :shared_to
  has_many :lists, through: :user_lists
  has_many :agendas, dependent: :destroy
  has_many :agenda_shares, dependent: :destroy
  has_many :shared_agendas, through: :agenda_shares, source: :agenda
  has_many :agenda_share_invites, dependent: :destroy
  has_many :agenda_notification_settings, dependent: :destroy
  has_many :agenda_invitations, dependent: :destroy
  has_many :agenda_reminders, dependent: :destroy
  has_many :agenda_reminder_deliveries, dependent: :delete_all
  has_many :emails, dependent: :destroy
  has_many :vows, dependent: :destroy
  has_many :anchors, dependent: :destroy
  has_many :summonses, dependent: :destroy
  has_many :action_events
  has_many :custom_charts
  has_many :user_surveys
  has_many :user_survey_responses
  has_many :push_subs, class_name: "UserPushSubscription", dependent: :destroy
  has_many :timers, dependent: :destroy
  has_many :job_applications, dependent: :destroy
  # Every beat on the board, for the handful of places that hold an id and have
  # to find the row it belongs to before trusting it.
  has_many :job_notes, through: :job_applications, source: :notes
  has_many :game_templates, dependent: :destroy
  has_many :game_plays, dependent: :destroy
  has_many :messages, dependent: :destroy
  has_many :conversations, dependent: :destroy
  has_many :conversation_actions, dependent: :destroy
  has_many :lore, dependent: :destroy
  has_many :familiar_activities, dependent: :delete_all
  # Nothing reads these: ideas live in Lore. The association stays until the
  # familiar_ideas table is dropped.
  has_many :familiar_ideas, dependent: :destroy
  has_many :rituals, dependent: :destroy
  has_many :hearth_spell_buttons, dependent: :destroy
  has_many :record_links, dependent: :destroy
  has_many :invocation_shapes, dependent: :destroy
  has_many :timer_pages, dependent: :destroy
  has_many :timer_quick_buttons, dependent: :destroy
  has_many :timer_share_tokens, dependent: :destroy
  has_many :user_dashboards, dependent: :destroy
  has_many :meal_builders, dependent: :destroy
  has_many :list_builders, dependent: :destroy
  has_many :boxes, dependent: :destroy
  has_many :box_shares, dependent: :destroy
  has_many :invoices, dependent: :destroy
  has_many :companies, dependent: :destroy
  has_many :short_links, dependent: :destroy
  has_many :tomes, dependent: :destroy
  has_many :spells, dependent: :destroy
  has_many :archetypes, dependent: :destroy
  has_many :instances, dependent: :destroy
  has_many :cast_logs, dependent: :destroy
  has_many :shared_spells, dependent: :destroy
  has_many :accessible_shared_spells, through: :shared_spells, source: :spell
  has_one :money_bucket
  has_many :quest_boards, dependent: :destroy
  has_one :avatar, dependent: :destroy
  def avatar = super || build_avatar
  # has_one :user_dashboard, dependent: :destroy
  # def user_dashboard; super() || build_user_dashboard; end
  has_many :crystals
  has_many :app_devices, dependent: :destroy
  has_many :app_device_submissions, dependent: :delete_all
  has_many :app_panels, dependent: :delete_all
  has_many :google_accounts, dependent: :destroy
  has_many :oracles, dependent: :destroy
  has_many :ciphers, dependent: :destroy

  has_many :chores, foreign_key: :created_by_user_id, dependent: :destroy
  has_many :chore_completions, dependent: :destroy
  has_many :chore_goals, dependent: :destroy
  has_many :chore_withdrawals, dependent: :destroy
  has_many :chore_transfers_sent,     class_name: "ChoreTransfer", foreign_key: :from_user_id, dependent: :destroy
  has_many :chore_transfers_received, class_name: "ChoreTransfer", foreign_key: :to_user_id,   dependent: :destroy
  has_many :chore_streaks, dependent: :destroy
  has_many :chore_dailies, dependent: :destroy
  has_many :production_scripts, dependent: :destroy
  has_many :spell_drafts, dependent: :destroy
  has_one :chore_household_membership, dependent: :destroy
  # chore_household_id is a denormalized cache of the membership FK so
  # chore endpoints can read the household without a join. Kept in
  # sync by ChoreHouseholdMembership commit callbacks.
  belongs_to :chore_household, optional: true

  has_many :access_grants, class_name: "Doorkeeper::AccessGrant", foreign_key: :resource_owner_id, dependent: :delete_all
  has_many :access_tokens, class_name: "Doorkeeper::AccessToken", foreign_key: :resource_owner_id, dependent: :delete_all

  search_terms :username, :email

  NICKNAME_LENGTH = 40
  # What they'd like to be called, shown to everyone without a name of their own for them
  # (PersonNames).
  normalizes :nickname, with: ->(nickname) { nickname.squish.presence }
  validates :nickname, length: { maximum: NICKNAME_LENGTH }

  has_secure_password validations: false
  # A link to set a new password. It stops working once the password changes,
  # so it can only be used once.
  generates_token_for(:password_reset, expires_in: 1.hour) { password_salt&.last(10) }

  after_save :confirm_guest
  after_save :ensure_default_agenda
  after_save -> { PersonNames.forget! }, if: :saved_change_to_nickname?
  # The invite's token goes when its account is made: whatever was waiting on them happens now.
  after_save -> { AgendaMembers.joined!(self) }, if: -> {
    saved_change_to_invitation_token? && invitation_token.nil?
  }
  # Familiar features are an allow-list, so a new account with an empty column
  # would arrive unable to do anything. Fail-closed is about a new FEATURE
  # nobody has considered yet, not about a new person — they get the default
  # set and get narrowed deliberately (see Familiar::Features).
  before_create { self.familiar_features = Familiar::Features::DEFAULT if familiar_features.blank? }
  before_create { self.feature_flags = ::FeatureFlag.guest_flags if guest? }
  after_save :settle_feature_flags
  validates :phone, uniqueness: { allow_nil: true }
  validate :proper_fields_present?

  scope :by_username, ->(username) { where("LOWER(username) = ?", username.to_s.downcase) }
  # Someone who has an account with this email; a guest's doesn't count.
  scope :by_email, ->(email) { where("LOWER(email) = ?", email.to_s.downcase).where.not(role: :guest) }

  # What their household can do with their boxes until sharing is set on one.
  enum :household_box_access, { hidden: 0, viewer: 1, editor: 2 }, prefix: true, validate: true
  after_update :refresh_box_access, if: :saved_change_to_household_box_access?

  enum :role, {
    guest:    5,
    standard: 0,
    admin:    10,
  }

  def self.me
    @@me ||= find_by(id: 1) || admin.first
  end

  def self.chelsea
    @@chelsea ||= find_by(id: 58_128)
  end

  def self.eve
    @@eve ||= find_by(id: 4)
  end

  singleton_class.alias_method :mom, :eve

  def me? = id == 1
  def chelsea? = id == 58_128
  def eve? = id == 4

  # Who may open Familiar at all. Not a general-user surface: the page can dispatch
  # Bash/Claude to the owner's Mac, so the roster is explicit.
  #
  # One rule for the page AND everything inside it. Familiar's own controller
  # listed three people while the hero's chips - quick actions, timers,
  # rituals - each carried their own copy that still said two, so the third
  # person got a row of buttons that every one of them answered with a 403.
  def familiar_access? = me? || chelsea? || eve?

  # The appearance choices, as `dark_mode` holds them. Nil, never chosen, follows the device.
  THEMES = [["Match device", ""], ["Light", "false"], ["Dark", "true"]].freeze

  # How big the familiar's thread text renders, as a percentage. Clamped rather than
  # validated: this is set from a stepper AND from a familiar talent acting on
  # "make the text bigger", and neither is a place to hand back an error.
  # 100 is the design size; the floor keeps the smallest text readable and
  # the ceiling keeps a bubble from being one word wide.
  FONT_SCALE_RANGE = (60..200)
  FONT_SCALE_STEP  = 10

  def familiar_font_scale(device=nil)
    familiar_size(:font_scale, device)
  end

  def familiar_font_scale=(value)
    set_familiar_size(:font_scale, value)
  end

  # How big the pet is drawn, as a percentage of its design size. The hero band
  # is as tall as the pet (see .familiar-char), so this is also how much of
  # the screen the thread gets - which is the half of it he actually asked for.
  # Same shape as FONT_SCALE_RANGE and clamped for the same reason: it is set
  # from a stepper and there is nowhere to show an error.
  PET_SCALE_RANGE = (60..160)
  PET_SCALE_STEP  = 10

  def familiar_pet_scale(device=nil)
    familiar_size(:pet_scale, device)
  end

  def familiar_pet_scale=(value)
    set_familiar_size(:pet_scale, value)
  end

  FAMILIAR_SIZE_RANGES = { font_scale: FONT_SCALE_RANGE, pet_scale: PET_SCALE_RANGE }.freeze

  # Both sizes are kept per device (the browser or app Familiar is open in, see
  # FamiliarController#familiar_device), because a phone and a Mac want different
  # ones. A device that hasn't picked a size uses the account's, which is what
  # the setting was before it was per device.
  def familiar_size(key, device=nil)
    range = FAMILIAR_SIZE_RANGES.fetch(key.to_sym)
    prefs = familiar_prefs.to_h
    raw = device.presence && prefs.dig("devices", device.to_s, key.to_s)
    raw = prefs[key.to_s] if raw.blank?
    raw.presence ? raw.to_i.clamp(range.min, range.max) : 100
  end

  # Without a device it sets the account's size, which every device that
  # hasn't picked its own follows.
  def set_familiar_size(key, value, device: nil)
    range = FAMILIAR_SIZE_RANGES.fetch(key.to_sym)
    scale = value.to_i.clamp(range.min, range.max)
    prefs = familiar_prefs.to_h
    if device.present?
      devices = prefs["devices"].to_h
      devices[device.to_s] = devices[device.to_s].to_h.merge(key.to_s => scale)
      self.familiar_prefs = prefs.merge("devices" => devices)
    else
      self.familiar_prefs = prefs.merge(key.to_s => scale)
    end
    scale
  end

  # Whether Affirmation sits in the actions list. It is the one built-in there
  # that fires straight off rather than opening its own options, and the one
  # that cannot be a saved ritual instead: a ritual runs deterministically
  # with no model call (Familiar::Rituals.run!) and an affirmation is a model
  # turn by definition. So it is a preference rather than a record, and
  # switching it off is what deleting a ritual would be for one of these.
  #
  # Absent means on, which is what it was for everybody before the switch
  # existed.
  def familiar_affirmation?
    familiar_prefs.to_h["affirmation"] != false
  end

  def familiar_affirmation=(value)
    on = ActiveModel::Type::Boolean.new.cast(value)
    self.familiar_prefs = familiar_prefs.to_h.merge("affirmation" => on.present?)
  end

  # Whether the kiosk rings and shows the familiar's timers, so it can be made quiet
  # without touching the chat - which is the home of the timers and always
  # shows them. A hearth holds its own (Conversation#timer_alerts?). Absent
  # means on, the behaviour before the switch existed.
  FAMILIAR_TIMER_ALERT_SURFACES = %w[kiosk].freeze

  def familiar_timer_alerts?(surface)
    familiar_prefs.to_h["timer_alerts"].to_h[surface.to_s] != false
  end

  def set_familiar_timer_alerts(surface, value)
    key = surface.to_s
    return unless FAMILIAR_TIMER_ALERT_SURFACES.include?(key)

    on = ActiveModel::Type::Boolean.new.cast(value).present?
    current = familiar_prefs.to_h["timer_alerts"].to_h
    self.familiar_prefs = familiar_prefs.to_h.merge("timer_alerts" => current.merge(key => on))
  end

  # What a hands-free session listens for, besides the message itself. Each is
  # a list of phrases matched against what was said with punctuation and case
  # dropped (voice/commands.js):
  #   wait    - said alone or at the end: hold the message until a send phrase
  #   send    - while held, said alone or at the end: send it now
  #   clear   - said alone or at the end: throw away what hasn't gone yet, or
  #             take back the last message when nothing is waiting
  #   stop    - said alone: end the session
  #   notes   - said alone: everything after it is kept as notes rather than
  #             sent, and summarized when the session ends
  #   meeting, interview - the same, kept as a meeting or an interview: in the
  #             app each line says who spoke, and an interview gets live tips
  #   address - said at the start: to the familiar directly, whatever mode is on.
  #             `{name}` is the thread's pet.
  # A list saved empty goes back to these, so there is always a way to send
  # what's held and a way out.
  VOICE_PHRASE_DEFAULTS = {
    wait:      ["wait", "hold on", "hang on"],
    send:      ["send", "send it", "go ahead", "okay ready", "ready", "done"],
    clear:     [
      "scratch that",
      "clear that",
      "forget that",
      "never mind",
      "clear the last message",
      "forget the last message",
    ],
    stop:      ["stop listening"],
    notes:     ["take notes", "start taking notes", "notes mode"],
    meeting:   ["meeting mode", "record the meeting", "start meeting mode"],
    interview: ["interview", "interview mode", "record the interview", "start interview mode"],
    chat:      ["chat mode", "command mode", "commands mode", "stop taking notes"],
    address:   ["hey {name}", "hey familiar"],
  }.freeze
  VOICE_PAUSE_RANGE   = (600..5000)
  VOICE_PAUSE_DEFAULT = 1500

  def familiar_voice
    saved = familiar_prefs.to_h["voice"].to_h
    phrases = VOICE_PHRASE_DEFAULTS.to_h { |kind, defaults|
      list = Array(saved[kind.to_s]).map(&:to_s).compact_blank
      [kind, list.presence || defaults]
    }
    pause = saved["pause_ms"].presence&.to_i || VOICE_PAUSE_DEFAULT
    phrases.merge(pause_ms: pause.clamp(VOICE_PAUSE_RANGE.min, VOICE_PAUSE_RANGE.max))
  end

  # `value` is a list, or the comma-separated text of the settings field.
  def set_familiar_voice(kind, value)
    key = kind.to_sym
    saved = familiar_prefs.to_h["voice"].to_h
    if key == :pause_ms
      saved = saved.merge("pause_ms" => value.to_i.clamp(VOICE_PAUSE_RANGE.min, VOICE_PAUSE_RANGE.max))
    elsif VOICE_PHRASE_DEFAULTS.key?(key)
      list = (value.is_a?(Array) ? value : value.to_s.split(",")).map { |phrase|
        phrase.to_s.downcase.gsub(/[^\p{Alnum}\s'{}]/, " ").squish
      }
      saved = saved.merge(key.to_s => list.compact_blank.uniq)
    else
      raise ArgumentError, "no voice setting called #{kind}"
    end
    self.familiar_prefs = familiar_prefs.to_h.merge("voice" => saved)
  end

  # Icons this person has most recently reacted with, newest first. Raw — see
  # Familiar::Reactions.recents_for for the list the picker row actually shows,
  # which pads this out with sensible defaults.
  def familiar_reaction_recents
    Array(familiar_prefs.to_h["reaction_recents"]).map(&:to_s).compact_blank
  end

  # Most-recently-used, so the six on the row are the six they keep reaching
  # for. Moves an already-present icon back to the front rather than repeating
  # it, which is what makes the row settle instead of churning.
  def remember_familiar_reaction!(value)
    list = ([value.to_s] + familiar_reaction_recents).uniq.first(Familiar::Reactions::RECENT_LIMIT)
    update!(familiar_prefs: familiar_prefs.to_h.merge("reaction_recents" => list))
  end

  # Parts of Familiar this person holds (see Familiar::Features). Stored rather than
  # derived from the id, so changing what someone can do is a data change and
  # not another branch keyed on who they are.
  def grant_familiar_features!(*features)
    update!(familiar_features: (Array(familiar_features) | features.flatten.map(&:to_s)).sort)
  end

  def revoke_familiar_features!(*features)
    update!(familiar_features: Array(familiar_features) - features.flatten.map(&:to_s))
  end

  def familiar_feature?(feature)
    Familiar::Features.enabled?(self, feature)
  end

  # Whether this person holds a flag through any of their feature roles (see
  # FeatureFlag). The admin holds every flag. A name that isn't a flag raises:
  # answering "no" to a typo hides it exactly where nobody looks.
  def feature?(flag)
    raise ArgumentError, "Unknown feature flag: #{flag}" unless ::FeatureFlag.valid?(flag)

    admin? || Array(feature_flags).include?(flag.to_s)
  end

  # Not a has_many: `merge_account` moves every has_many from a guest onto the
  # account it merges into, and a role belongs to the person, not their data.
  def feature_roles
    ::FeatureRole.where(id: ::UserFeatureRole.where(user_id: id).select(:feature_role_id))
  end

  def refresh_feature_flags!
    flags = ::FeatureFlag.flags_for(self)
    update_column(:feature_flags, flags) unless flags == feature_flags
  end

  # Registration is complete once a person is neither a guest nor holding an
  # unanswered invitation, however they got there.
  def just_registered?
    return false if guest? || invited?

    (
      previously_new_record? ||
      saved_change_to_role?(from: "guest") ||
      saved_change_to_invitation_token?(to: nil)
    )
  end

  # Trusted household members who should never be IP-banned. They share the
  # home IP, so a burst of legit requests from the house can trip the
  # spam/stale-CSRF heuristics and ban everyone behind it.
  PERMA_SAFE_IDS = [1, 4, 58_128].freeze
  def perma_safe? = id.in?(PERMA_SAFE_IDS)

  # Friendly display name for personalized greetings (the familiar, notifications,
  # etc.). No first_name column exists on this table, so this is a simple
  # id-map fallback to `username`. Add a column later if the map grows.
  def first_name
    case id
    when 1       then "Rocco"
    when 58_128  then "Chelsea"
    when 4       then "Eve"
    else username.presence || "friend"
    end
  end

  alias mom? eve?

  # "Perceived today" — the date the user mentally still considers as today,
  # using a 3am rollover instead of midnight. At 1am-2:59am local, this
  # returns yesterday's calendar date. Both the FE (agenda.js#dayKey) and
  # the BE consult this for default-date logic so they always agree.
  def perceived_today
    zone = ActiveSupport::TimeZone[timezone] || Time.zone
    now = zone.now
    date = now.to_date
    date -= 1 if now.hour < 3
    date
  end

  # Returns `[id]` (self only) when the user has no household so callers
  # don't have to branch on it.
  def chore_household_user_ids
    return [id] if chore_household_id.nil?

    User.where(chore_household_id: chore_household_id).pluck(:id)
  end

  def accessible_chores
    return Chore.none if chore_household_id.nil?

    Chore.where(chore_household_id: chore_household_id).active.visible_to_user(id)
  end

  def can_manage_chores?
    chore_household&.manager?(self) || false
  end

  # Current balance — paid pebbles + achieved-goal bonuses, less all
  # withdrawals/sent transfers. Reads from indexed columns; safe to call
  # per-render.
  def chore_balance
    chore_balance_breakdown[:balance]
  end

  # Single-pass aggregate for the balance header — earned/bonuses/
  # withdrawn fetched in sum-queries against indexed (user_id, *)
  # columns, then assembled. Also returns today's earnings cheaply so
  # the Today header doesn't need an extra round-trip.
  def chore_balance_breakdown(day=nil)
    day ||= ChoreDay.current(self)
    today_sum_sql = ActiveRecord::Base.sanitize_sql_array([
      "COALESCE(SUM(CASE WHEN day_key = ? THEN paid_pebbles ELSE 0 END), 0)",
      day,
    ])
    earned, today_earnings = chore_completions.pick(
      Arel.sql("COALESCE(SUM(paid_pebbles), 0)"),
      Arel.sql(today_sum_sql),
    ) || [0, 0]
    bonuses   = chore_goals.achieved.sum(:awarded_pebbles)
    withdrawn = chore_withdrawals.sum(:amount_pebbles)
    sent      = chore_transfers_sent.sum(:amount_pebbles)
    received  = chore_transfers_received.sum(:amount_pebbles)
    {
      balance:        earned.to_i + bonuses.to_i + received.to_i - withdrawn.to_i - sent.to_i,
      today_earnings: today_earnings.to_i,
    }
  end

  # Every box they can open: their own, and the ones shared with them. A fresh
  # query every time, unlike `boxes`.
  def inventory_boxes
    Box.visible_to(self)
  end

  def refresh_box_access
    BoxAccess.refresh!(id)
    # What differs from the default has changed, for boxes with sharing of
    # their own as well.
    ActiveRecord.after_all_transactions_commit { BoxAccess.send_sharing(id, Box.where(user_id: id, own_sharing: true)) }
  end

  # Owned agendas + agendas shared with this user.
  def accessible_agendas
    Agenda.where(user_id: id).or(Agenda.where(id: shared_agendas.select(:id)))
  end

  # Owned + editable-shared, minus read-only calendars (e.g. the synced
  # Birthdays agenda). Used to gate item/schedule mutations and the FE
  # editable flag.
  #
  # Both :editor and :owner — the permission hierarchy is cumulative, and a
  # co-owner of a joint calendar is an editor of it. Matching only :editor
  # locked co-owners out of the calendar they share. Keep in step with
  # `Agenda#editable_by?`, the single-record form of the same question.
  def editable_agendas
    Agenda.where(user_id: id).or(
      Agenda.where(id: agenda_shares.where(permission: [:editor, :owner]).select(:agenda_id)),
    ).where.not(read_only: true)
  end

  # Everything on their calendars, and events they've been asked to on
  # calendars they aren't on.
  def accessible_agenda_items
    calendar_agenda_items.or(AgendaItem.where(id: agenda_invitations.select(:agenda_item_id)))
  end

  # Only what's on calendars they own or share.
  def calendar_agenda_items
    AgendaItem.where(agenda_id: accessible_agendas.select(:id))
  end

  # Everyone they already deal with here, who an event can ask by name: the
  # people on any calendar they're on, and the contacts linked to an account.
  def known_people
    calendars = accessible_agendas.select(:id)
    User.where(id: AgendaShare.where(agenda_id: calendars).select(:user_id)).or(
      User.where(id: Agenda.where(id: calendars).select(:user_id)),
    ).or(
      User.where(id: contacts.where.not(friend_id: nil).select(:friend_id)),
    ).where.not(id: id)
  end

  # Events they were asked to and haven't said they can't go to, whoever's calendar they're on.
  def asked_agenda_items
    asked = agenda_invitations.where.not(status: :declined)
    AgendaItem.where(id: asked.select(:agenda_item_id))
  end

  def editable_agenda_items
    AgendaItem.where(agenda_id: editable_agendas.select(:id))
  end

  # Aggregate items (real + phantoms) across every accessible agenda, and the
  # events they were asked to elsewhere, less any they've said they can't go to.
  # Three SQL queries: agendas (with users eager-loaded), items, schedules.
  # The agendas query feeds preloaded_agendas so phantom-building's
  # `agenda.user` doesn't fire per-schedule lookups.
  def agenda_items_for_range(from, to)
    agendas = accessible_agendas.includes(:user).to_a
    items = Agenda.items_for_range_in(
      agendas.map(&:id),
      from, to,
      reference_user:    self,
      preloaded_agendas: agendas,
      invited_item_ids:  agenda_invitations.where.not(status: :declined).pluck(:agenda_item_id)
    )
    declined = agenda_invitations.declined.pluck(:agenda_item_id).to_set
    items.reject { |item| declined.include?(item.id) }
  end

  def agenda_items_for(date)
    agenda_items_for_range(date, date)
  end

  def agenda_visible_items_for(date)
    agenda_items_for(date).select { |item| item.visible_on?(date) }
  end

  def agenda_carry_over_items
    # Cutoff = perceived-today's local midnight. Tasks scheduled for what
    # the user still considers "today" (i.e. yesterday's calendar date at
    # 1am-2:59am) stay in their day section, NOT carry-over.
    # Tasks completed today stay in the section as crossed-out — matches
    # how today-scheduled items behave when checked off.
    zone = ActiveSupport::TimeZone[timezone] || Time.zone
    today_start = zone.local(perceived_today.year, perceived_today.month, perceived_today.day)
    accessible_agenda_items
      .where(kind: :task)
      .where(start_at: ...today_start)
      .where("completed_at IS NULL OR completed_at >= ?", today_start)
      .order(:start_at)
  end

  def self.auth_from_basic(basic_auth)
    username, password = basic_auth.split(":", 2)
    attempt_login(username, password)
  end

  # An account with no email of its own takes one it has shown to be theirs, such as the Google
  # account they connect, unless it's already someone else's.
  def adopt_email(address)
    return if email.present? || address.blank? || guest?
    return if User.by_email(address).where.not(id: id).exists?

    update(email: address)
  end

  # `username` may be the account's email instead, which is what many people reach for.
  def self.attempt_login(username, password)
    user = by_username(username).first
    user ||= by_email(username).first if username.to_s.include?("@")

    return if user.blank?
    return user if user.authenticate(password)

    # A live device-login code stands in for the password, once. Checked
    # after the real password so the normal path costs no extra query.
    DeviceLoginToken.claim_code(user, password)
  rescue PG::CharacterNotInRepertoire, ArgumentError
    nil # Bad username passed
  end

  def self.find_or_create_by_filtered_params(raw_params)
    return User.new if raw_params.blank?

    user_scope = User.all
    user_scope = user_scope.where("lower(username) = ?", raw_params[:username].to_s.downcase.squish) if raw_params[:username].present?
    user_scope = user_scope.where(phone: raw_params[:phone].gsub(/[^0-9]/, "").last(10)) if raw_params[:phone].present?
    user_scope = user_scope.where(raw_params.except(:username, :phone))
    user_scope.first || User.new(raw_params)
  end

  def self.id_of(user_or_id)
    user_or_id.is_a?(::User) ? user_or_id.id : user_or_id.to_i
  end

  def self.ids_of(user_or_ids)
    case user_or_ids
    when ::User then [user_or_ids.id]
    when ::ActiveRecord::Relation then user_or_ids.ids
    else ::Array.wrap(user_or_ids)
    end
  end

  def account_has_data?
    self.class.reflections.values.find { |reflection|
      next unless reflection.is_a?(ActiveRecord::Reflection::HasManyReflection)

      send(reflection.name).any?
    }.present?
  end

  def merge_account(guest_account)
    self.class.reflections.each_value { |reflection|
      next unless reflection.is_a?(ActiveRecord::Reflection::HasManyReflection)

      fk = reflection.options[:foreign_key] || :user_id
      guest_account.send(reflection.name).update_all(fk => id)
    }

    guest_account.destroy
  end

  def self.timezone(&block)
    return "America/Denver" unless block_given?

    Time.use_zone(timezone) {
      block.call
    }
  end

  # The zone picked at sign-up from the device or browser that made the account, or on the
  # Agenda's Account page. Accounts from before there was one are on Denver time.
  def timezone(&block)
    zone = self[:timezone].presence || User.timezone
    return zone unless block_given?

    Time.use_zone(zone) {
      block.call
    }
  end

  # Only a zone the clock knows is kept, so a device reporting something odd at sign-up leaves
  # the account on the default rather than refusing it.
  def timezone=(zone)
    self[:timezone] = ActiveSupport::TimeZone[zone.to_s.strip] ? zone.to_s.strip : nil
  end

  # The zones to pick from, as [name, zone], with the account's own included when it's one the
  # list doesn't name.
  def timezone_options
    options = ActiveSupport::TimeZone.all.group_by { |zone| zone.tzinfo.name }.map { |name, zones|
      ["(GMT#{zones.first.formatted_offset}) #{zones.map(&:name).join(", ")}", name]
    }
    return options if options.any? { |_name, zone| zone == timezone }

    [[timezone, timezone], *options]
  end

  def parse_time(time_str, format=nil)
    timezone {
      if format.nil?
        Time.zone.parse(time_str)
      else
        Time.strptime(time_str, format)
      end
    }
    # parse_time("02/06/25 4:52pm", "%m/%d/%y %I:%M%p")
  end

  def me?
    id == 1 && admin?
  end

  def see!
    # last logged in at NOW
  end

  def address_book
    @address_book ||= AddressBook.new(self)
  end

  def update_with_password(new_attrs)
    should_require_current_password = !guest?
    update(new_attrs)
  end

  def update_avatar(character)
    avatar.update_by_builder(character)
  end

  def owns_list?(list)
    !!user_lists.where(list_id: list.try(:id)).try(:is_owner)
  end

  def assign_invitation_token
    self.invitation_token ||= loop do
      lower_alpha = ("a".."z").to_a
      upper_alpha = ("A".."Z").to_a
      numeric = (0..9).to_a
      alpha_num = (lower_alpha + upper_alpha + numeric)
      token = "#{alpha_num.sample(3).join}-#{alpha_num.sample(3).join}"
      break token unless self.class.where(invitation_token: token).any?
    end
  end

  # What this person calls `other`: the first nickname on their contact for
  # them, else `other`'s first name.
  def name_for(other)
    return if other.nil?

    nickname = contacts.find_by(friend_id: other.id)&.nickname.to_s.split(",").first.to_s.strip
    nickname.presence || other.first_name
  end

  def display_name
    username.presence || phone.gsub(/[^\d]/, "").presence || "<User:#{id}>"
  end

  def default_list
    (user_lists.find_by(default: true) || user_lists.first).try(:list)
  end

  def accessible_spells
    Spell.select("DISTINCT spells.*").joins(
      <<-SQL.squish,
        LEFT JOIN shared_spells ON shared_spells.spell_id = spells.id AND shared_spells.user_id = #{id}
      SQL
    ).where("spells.user_id = :id OR shared_spells.user_id = :id", id: id)
  end

  def primary_push_sub(channel: :speak)
    push_subs.for_channel(channel).where.not(registered_at: nil).order(registered_at: :desc).first
  end

  # Newest first, because the fan-out is SERIAL and the device most recently
  # seen is the one most likely to still be listening. Unordered, this came back
  # in insertion order — every abandoned endpoint ahead of the live one, each
  # costing up to READ_TIMEOUT seconds, with the phone in their pocket last in
  # the queue and first to be lost to anything that cuts the process short.
  def all_push_subs_for_channel(channel)
    push_subs.for_channel(channel).where.not(registered_at: nil).order(registered_at: :desc)
  end

  CHORE_NOTIFY_KINDS = %i[transfer_received own_goal_achieved other_goal_achieved chore_assigned].freeze

  def wants_chore_notification?(kind)
    return false unless CHORE_NOTIFY_KINDS.include?(kind.to_sym)

    # Empty hash = subscribed to everything. Users opt OUT individually.
    chore_notify_prefs.fetch(kind.to_s, true) != false
  end

  def ordered_lists
    lists.includes(:user_lists).where(user_lists: { user_id: id }).order("user_lists.sort_order")
  end

  def list_by_name(name)
    List.by_name_for_user(name, self)
  end

  def invite!(list)
    user_lists.create(list_id: list.id)
    return unless Rails.env.production?
    return if phone.blank?

    message = "You've been added to the list: \"#{list.name.titleize}\". Click the link below to join:\n"
    if invited?
      message += Rails.application.routes.url_helpers.register_url(invitation_token: invitation_token)
    else
      message += Rails.application.routes.url_helpers.list_url(list)
    end
    # Is the other user required to opt-in first?
    SmsWorker.perform_async(phone, message)
  end

  def invited?
    invitation_token.present?
  end

  def confirmed?
    persisted? && !guest?
  end

  # Every real (non-guest) user gets a starter agenda named after their
  # username. Saves the user from staring at an empty "Create your first one."
  # screen on signup, and gives shared/aggregated views something to render
  # immediately. Guests skip this (they're temporary). Existing users with no
  # agendas get one the next time they save (cheap idempotent backfill).
  #
  # Public so the AgendasController can call it as a before_action — visiting
  # /agenda should never make the user click through an empty state.
  #
  # Someone who can already add to a calendar shared with them has something
  # to render, and a calendar of their own would only be a second place new
  # events could land by mistake.
  def ensure_default_agenda
    return if guest?
    return if username.blank?
    return if agendas.exists?
    return if agenda_shares.where(permission: [:editor, :owner]).exists?

    agendas.create(name: username)
  end

  private

  # Joining hands over every role given to sign-ups; any change of role (a guest
  # registering, someone made admin) means a different set of flags.
  def settle_feature_flags
    registered = just_registered?
    return unless registered || saved_change_to_role?

    give_sign_up_feature_roles if registered
    refresh_feature_flags!
  end

  def give_sign_up_feature_roles
    rows = ::FeatureRole.given_to_sign_ups.ids.map { |role_id|
      { user_id: id, feature_role_id: role_id }
    }
    return if rows.empty?

    ::UserFeatureRole.insert_all(rows, unique_by: [:user_id, :feature_role_id])
  end

  def confirm_guest
    return unless guest?

    update(role: :standard) if username.present?
  end

  def proper_fields_present?
    return false if guest?

    if invited?
      if phone.blank? && username.blank? && email.blank?
        errors.add(:base, "User must have a Username, Phone Number or Email")
      end
    else
      if new_record?
        password_length = @password.try(:length).to_i
        errors.add(:password, "must be at least 8 and no more than 32 characters.") if password_length < 8 || password_length > 32
      end
      valid_presence?(:password_digest, :password)
      valid_presence?(:username)
      confirmation_matches_password
      username_constraints
      format_phone
      correct_current_password
    end
  end

  def valid_presence?(sym, error_sym=nil)
    error_sym ||= sym
    errors.add(error_sym, "must be present.") if send(sym).blank?
  end

  def format_phone
    return if phone.blank?

    stripped_phone = phone.gsub(/[^0-9]/, "").last(10)

    if stripped_phone.length == 10
      self.phone = stripped_phone
    elsif stripped_phone.present?
      errors.add(:phone, "must be a valid, 10 digit number.")
    else
      self.phone = nil
    end
  end

  def correct_current_password
    return unless should_require_current_password

    errors.add(:current_password, "wasn't right.") unless authenticate(current_password)
  end

  def confirmation_matches_password
    errors.add(:password, "must match confirmation.") unless @password == @password_confirmation
  end

  def username_constraints
    self.username = username.to_s.squish

    if User.by_username(username).where.not(id: id).any?
      errors.add(:base, "Sorry! That username has already been taken.")
      return
    end
    errors.add(:username, "must be between 3 and 20 characters in length.") if username.length < 3 || username.length > 20
    errors.add(:username, "can only contain alphanumeric characters.") unless (username =~ /[^a-zA-Z0-9_-]/).nil?
  end
end
