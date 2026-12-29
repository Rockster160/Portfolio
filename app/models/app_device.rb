# == Schema Information
#
# Table name: app_devices
#
#  id                   :bigint           not null, primary key
#  apns_environment     :text
#  apns_token           :text
#  app                  :text             default("familiar"), not null
#  app_version          :text
#  features             :jsonb            not null
#  last_seen_at         :datetime
#  model                :text
#  name                 :text
#  os_version           :text
#  permissions          :jsonb            not null
#  platform             :text
#  preferences          :jsonb            not null
#  push_to_start_tokens :jsonb            not null
#  revoked_at           :datetime
#  sources              :jsonb            not null
#  timezone             :text
#  token_digest         :text             not null
#  waiting_on           :jsonb            not null
#  widget_push_token    :text
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  user_id              :bigint           not null
#
class AppDevice < ApplicationRecord
  TOKEN_PREFIX = "app_".freeze
  FEATURES = AppDevices::Features::KEYS
  PERMISSION_FEATURES = AppDevices::Features::PERMISSION_KEYS
  PERMISSION_STATES = [:granted, :denied, :undetermined].freeze
  # The apps a device can be signed in to, each known by the name its web view
  # adds to the user agent (AppIdentity on the phone). Every feature names the
  # apps that have it (AppDevices::Features).
  #
  # An app with `channels` hears exactly those, with no choice on its page.
  APPS = {
    familiar: { name: "Familiar", user_agent: "ArcanaFamiliar" },
    lists:    { name: "Lists", user_agent: "ListsiOS" },
    # Registers its notification buttons itself rather than reading them off
    # each push, so it names the categories it has.
    agenda:   {
      name:       "Agenda",
      user_agent: "AgendaiOS",
      categories: ["agenda.invite"],
      channels:   [:agenda],
    },
  }.freeze
  # What each kind of device calls itself, by the `platform` it signs in with.
  PLATFORMS = {
    ios:    { name: "iOS", battery: :phone },
    ipados: { name: "iPadOS", battery: :ipad },
    macos:  { name: "macOS", battery: :mac },
  }.freeze
  DEFAULT_PREFERENCES = {
    push_badges:                   true,
    native_push_replaces_web_push: false,
    push_channels:                 [:familiar, :timers, :chores, :whisper, :speak],
    live_activities_for_timers:    true,
    live_activities_for_alarms:    true,
    live_activities_push_to_start: true,
    alarms_ring_alarms:            true,
    alarms_ring_timers:            false,
    commands_show_confirmations:   true,
    battery_writes_dashboard:      true,
    location_mode:                 :significant,
    location_visits:               true,
    location_regions:              true,
    location_feeds_travel:         true,
    location_minimum_meters:       150,
    health_logs_workout_event:     true,
    health_daily_totals:           false,
    calendar_days_back:            7,
    calendar_days_ahead:           60,
    calendar_identifiers:          [],
    reminders_include_completed:   false,
    reminder_list_identifiers:     [],
    opens_to:                      "",
    list_badge:                    false,
  }.freeze

  belongs_to :user
  has_many :submissions, class_name: "AppDeviceSubmission", dependent: :delete_all
  has_many :live_activities, class_name: "AppLiveActivity", dependent: :delete_all

  scope :active, -> { where(revoked_at: nil) }
  scope :pushable, -> { active.where.not(apns_token: [nil, ""]) }
  # Devices whose widgets the server can redraw: through the widget push token
  # (iOS 26 on), or, for Lists, a silent push that has the app redraw them.
  scope :widget_reachable, -> {
    active.where.not(widget_push_token: [nil, ""]).or(
      active.where(app: :lists).where.not(apns_token: [nil, ""]),
    )
  }

  # Returns the device and the raw token. Only the digest is stored, so the raw
  # token exists in exactly one place afterwards: the phone's keychain.
  def self.issue!(user, **attrs)
    raw = "#{TOKEN_PREFIX}#{SecureRandom.urlsafe_base64(32)}"
    defaults = AppDevices::Features.defaults_for(app_named(attrs[:app]))
    device = create!(user: user, token_digest: digest(raw), features: defaults, **attrs)
    [device, raw]
  end

  # The app a web view's user agent names, or nil for anything else.
  def self.app_from_user_agent(user_agent)
    APPS.find { |_app, about| user_agent.to_s.include?(about[:user_agent]) }&.first
  end

  # An app from before there was more than one never said which it was.
  def self.app_named(app)
    APPS.key?(app.to_s.to_sym) ? app.to_s.to_sym : :familiar
  end

  # Where each app's TestFlight or App Store link is kept once there is one, so
  # it can change without a deploy: Familiar's on the devices page, Agenda's
  # from its bin/testflight.
  def self.install_url(app=:familiar) = DataStorage[:"#{app_named(app)}_ios_install_url"].presence

  # A TestFlight link needs TestFlight first; an App Store link opens the app's page.
  def self.testflight?(link) = URI(link.to_s).host.to_s.end_with?("testflight.apple.com")

  def self.install_url=(url)
    save_install_url(:familiar, url)
  end

  def self.save_install_url(app, url)
    url = url.to_s.strip
    raise ArgumentError, "An install link starts with https://" if url.present? && !url.start_with?("https://")

    DataStorage[:"#{app_named(app)}_ios_install_url"] = url.presence
  end

  def self.digest(raw)
    Digest::SHA256.hexdigest(raw.to_s)
  end

  def self.token?(raw)
    raw.to_s.start_with?(TOKEN_PREFIX)
  end

  def self.authenticate(raw)
    return unless token?(raw)

    active.find_by(token_digest: digest(raw))
  end

  # Who the app in this web view is signed in as, from the signed cookie its sign-in leaves
  # (AppSignIn). Nil once the device is signed out.
  def self.user_id_for(id)
    active.where(id: id).pick(:user_id) if id.present?
  end

  def self.for_push(user, feature=:push)
    pushable.where(user: user).select { |device| device.feature?(feature) }
  end

  def feature?(key)
    Array(features).map(&:to_s).include?(key.to_s)
  end

  # Which of APPS the device is signed in to.
  def app_key = self.class.app_named(app)

  def app_name = APPS.dig(app_key, :name)

  def lists? = app_key == :lists

  def knows_category?(category) = Array(APPS.dig(app_key, :categories)).include?(category.to_s)

  # A feature this device can't run at all: one its app doesn't have, or one
  # this kind of device can't, like Live Activities on a Mac (the app says
  # which). The page leaves them out, and one can never be switched on.
  def available?(key)
    return false unless AppDevices::Features.keys_for(app_key).include?(key.to_s.to_sym)

    permission(key) != :unavailable
  end

  # Whether iOS lets this feature run on the phone. Only the permission
  # features ever wait on this.
  def permitted?(key)
    return false unless available?(key)
    return true unless PERMISSION_FEATURES.include?(key.to_s.to_sym)

    permission(key) == :granted
  end

  def permission(key)
    permissions.to_h[key.to_s].presence&.to_sym || :undetermined
  end

  # Why a feature asked for isn't on, said to the person who asked. Nil when
  # it's on, or waiting on a permission (which says so by itself).
  def refusal(key)
    return nil if feature?(key) || waiting?(key)
    return "#{name} can't run this." unless available?(key)
    return "Allow it in the app on #{name} first." if PERMISSION_FEATURES.include?(key.to_s.to_sym)

    "Not switched on."
  end

  # Asked for, and not allowed yet: switched on by itself the next time the
  # app says it's allowed, which it says every time it comes to the front.
  def waiting?(key)
    Array(waiting_on).include?(key.to_s)
  end

  def preference(key)
    stored = (preferences || {})[key.to_s]
    stored.nil? ? DEFAULT_PREFERENCES[key.to_sym] : stored
  end

  def preference?(key)
    preference(key).present? && preference(key) != "false"
  end

  def all_preferences
    DEFAULT_PREFERENCES.to_h { |key, _| [key, preference(key)] }
  end

  # The channels are the familiar's, so an app without the choice hears only
  # the ones it names, if any.
  def push_channel?(channel)
    fixed = APPS.dig(app_key, :channels)
    return fixed.include?(channel.to_s.to_sym) if fixed
    return false unless AppDevices::Features.option?(app_key, :push_channels)

    # A channel since taken off the choices stays off, whatever was saved.
    return false unless AppDevices::Features::PUSH_CHANNELS.key?(channel.to_s.to_sym)

    Array(preference(:push_channels)).map(&:to_s).include?(channel.to_s)
  end

  # The device page's form. A permission feature switches on only once the
  # phone has been allowed it, so a form can't turn on what iOS won't run:
  # one asked for before then (`want`) waits for it, until it's allowed or
  # switched off again (`cancel`).
  def configure!(features: nil, preferences: nil, want: nil, cancel: nil)
    attrs = {}
    attrs[:features] = allowed_features(features) unless features.nil?
    if want || cancel
      waiting = (Array(waiting_on) | [want.to_s].compact_blank) - [cancel.to_s]
      attrs[:waiting_on] = still_waiting(waiting, attrs[:features] || self.features)
    end
    attrs[:preferences] = self.preferences.to_h.merge(cast_preferences(preferences)) unless preferences.nil?
    update!(attrs)
    nudge!(settings: true)
    # The Lists icon count follows Opens to and its own switch.
    AppPush.reload_widgets_later(user) if lists?
  end

  # What the phone says about itself: what iOS allows, and which calendars and
  # reminder lists there are to choose from. `turn_on` is what was just asked
  # for with a tap on the phone. Anything asked for switches on once iOS allows
  # it, then or on any report after; one iOS no longer allows switches off.
  def report!(permissions: nil, sources: nil, turn_on: nil, unavailable: nil)
    if permissions
      states = permissions.to_h.to_h { |key, state| [key.to_s, state.to_s] }
      states = states.select { |key, state|
        PERMISSION_FEATURES.include?(key.to_sym) && PERMISSION_STATES.include?(state.to_sym)
      }
      self.permissions = self.permissions.to_h.merge(states)
    end
    unless unavailable.nil?
      missing = Array(unavailable).map(&:to_s) & FEATURES.map(&:to_s)
      kept = self.permissions.to_h.reject { |_key, state| state == "unavailable" }
      self.permissions = kept.merge(missing.index_with { "unavailable" })
    end
    self.sources = sources.to_h if sources
    wanted = Array(waiting_on) | Array(turn_on).map(&:to_s)
    self.features = allowed_features(Array(features) | wanted)
    self.waiting_on = still_waiting(wanted, features)
    save!
  end

  # Runs one of the phone's own tasks (a sync, a battery send) from the site.
  def run!(task)
    raise ArgumentError, "Unknown task" unless AppDevices::Features::TASKS.include?(task.to_s.to_sym)

    nudge!(device_task: task.to_s)
  end

  def nudge!(data)
    AppDevicePushWorker.perform_async(id, data.deep_stringify_keys)
  end

  def test_push!(kind)
    case kind.to_s
    when "badge"
      AppPush.deliver_to(self, { aps: { badge: 1 } })
    else
      test = { title: app_name, body: "Native push is working.", tag: "test-push" }
      AppPush.deliver_to(self, AppPush.alert_payload(self, test, channel: :speak))
    end
  end

  def revoked? = revoked_at.present?

  def platform_name = PLATFORMS.dig(platform.to_s.to_sym, :name) || "iOS"

  # The dashboard's name for this device's own battery: phone, ipad or mac.
  def battery_key = PLATFORMS.dig(platform.to_s.to_sym, :battery) || :phone

  # The device that goes where they go, so its position is theirs.
  def phone? = battery_key == :phone

  def revoke!
    update!(revoked_at: Time.current, apns_token: nil, widget_push_token: nil)
  end

  # Throttled so a phone polling widgets doesn't write a row on every request.
  def seen!
    return if last_seen_at.present? && last_seen_at > 1.minute.ago

    update_columns(last_seen_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
  end

  # Each link comes as the phone runs and draws it, and again for the watch
  # wherever the watch's differs: what only the watch runs, what it does
  # instead of opening a page, an icon only one of them draws. An app refuses
  # a kind it doesn't know, and every hot link with it, so an app from before
  # voice links reads only the folders.
  def serialize
    hot_links = hot_links_for(:phone)
    phone = hot_links.index_by { |link| link["id"] }
    watch_only = hot_links_for(:watch).reject { |link| link == phone[link["id"]] }
    folders = watch_only.select { |link| link.dig("action", "kind") == "folder" }
    {
      id:                   id,
      app:                  app,
      name:                 name,
      platform:             platform,
      model:                model,
      os_version:           os_version,
      app_version:          app_version,
      timezone:             timezone,
      apns_token:           apns_token,
      apns_environment:     apns_environment,
      push_to_start_tokens: push_to_start_tokens,
      widget_push_token:    widget_push_token,
      features:             features,
      preferences:          all_preferences,
      permissions:          permissions,
      sources:              sources,
      hot_links:            hot_links,
      hot_link_folders:     folders,
      hot_link_watch_only:  watch_only,
      hot_link_places:      AppDevices::HotLinkPlaces.call(user),
      dark_mode:            user.dark_mode,
      app_icon:             (AppDevices::OpensTo.pet(user, preference(:opens_to)) unless lists?),
      last_seen_at:         last_seen_at,
      created_at:           created_at,
    }
  end

  private

  # The phone runs each link as its menu does, and its widgets draw any icon.
  def hot_links_for(place)
    icons = AppDevices::HotLinkIcons.new(user)
    key = place == :phone ? :phone_menu : place
    Array(user.hot_links).filter_map { |link|
      shown = AppDevices::HotLinks.in_place(link, key)
      icons.with_image(shown, place, instead: link.dig("instead", "phone_menu")) if shown
    }
  end

  def allowed_features(list)
    keys = Array(list).map(&:to_s) & FEATURES.map(&:to_s)
    keys.select { |key| permitted?(key) }
  end

  # The ones asked for that need a permission this device can give and
  # hasn't yet.
  def still_waiting(keys, on)
    keys = Array(keys).map(&:to_s) & PERMISSION_FEATURES.map(&:to_s)
    keys.select { |key| available?(key) } - Array(on).map(&:to_s)
  end

  def cast_preferences(raw)
    raw.to_h.each_with_object({}) { |(key, value), cast|
      case key.to_s
      when "opens_to" then next cast["opens_to"] = opens_to_module.cast(user, value)
      when "list_badge" then next cast["list_badge"] = boolean(value)
      end

      option = AppDevices::Features::OPTIONS[key.to_s.to_sym]
      next if option.nil?

      cast[option.key.to_s] = cast_option(option, value)
    }.compact
  end

  def boolean(value) = ActiveModel::Type::Boolean.new.cast(value) || false

  # Each app opens to its own kind of page: Familiar to a chat or hearth, Lists
  # to a list.
  def opens_to_module
    lists? ? AppDevices::ListOpensTo : AppDevices::OpensTo
  end

  def cast_option(option, value)
    case option.type
    when :boolean
      ActiveModel::Type::Boolean.new.cast(value) || false
    when :select
      option.choices.key?(value.to_s.to_sym) ? value.to_s : nil
    when :number
      value.to_i.clamp(option.minimum, option.maximum)
    when :channels
      Array(value).map(&:to_s) & option.choices.keys.map(&:to_s)
    when :sources
      Array(value).compact_blank.map(&:to_s)
    end
  end
end
