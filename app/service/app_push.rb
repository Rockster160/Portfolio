# Native pushes to the phone app, alongside web push. WebPushNotifications.send_to
# hands every payload here first, so anything that already notifies (Familiar,
# timers, agenda, chores, Arcana) reaches the app without its caller knowing.
#
# Unlike web push, a native push may be silent: a badge-only count, or a
# background push telling the app to take a notification back off the screen.
module AppPush
  module_function

  ALERT_KEYS = [:title, :body].freeze
  # Notifications from these channels break through Focus, the way a ringing
  # timer should.
  TIME_SENSITIVE = [:timers].freeze

  def devices(user, channel=nil, feature: :push)
    return [] if user.blank?

    found = AppDevice.for_push(user, feature)
    channel ? found.select { |device| device.push_channel?(channel) } : found
  end

  def any_for?(user, channel)
    devices(user, channel).any?
  end

  # A person who has switched native push on and asked it to stand in for the
  # home-screen web app hears each thing once, not once per surface.
  def replaces_web_push?(user, channel)
    devices(user, channel).any? { |device| device.preference?(:native_push_replaces_web_push) }
  end

  def deliver(user, payload, channel: :speak)
    targets = devices(user, channel)
    return [] if targets.empty?

    payload = payload.to_h.deep_symbolize_keys
    data = payload[:data].to_h
    count = data.key?(:count) ? data[:count] : payload[:count]

    if payload[:title].blank? && payload[:body].blank?
      return quiet(targets, payload, count)
    end

    targets.map { |device|
      deliver_to(device, alert_payload(device, payload, channel: channel, count: count))
    }
  end

  # What a notification looks like to the app. Keys outside `aps` are read by
  # the app and its notification service extension.
  def alert_payload(device, payload, channel:, count: nil)
    data = payload[:data].to_h
    aps = {
      alert:             { title: payload[:title].presence, body: payload[:body].presence }.compact,
      sound:             sound_file(payload[:sound].presence || data[:sound].presence),
      "thread-id":       channel.to_s,
      "mutable-content": 1,
    }
    aps[:badge] = count.to_i if !count.nil? && device.preference?(:push_badges)
    aps[:"interruption-level"] = "time-sensitive" if TIME_SENSITIVE.include?(channel.to_sym)

    actions = Array(payload[:actions].presence || data[:actions])
    answer = payload[:answer] || data[:answer]
    category = payload[:category].presence || data[:category].presence
    if actions.any? && device.feature?(:actionable_notifications)
      aps[:category] = "familiar.dynamic"
    elsif actions.any? && category && device.knows_category?(category)
      aps[:category] = category
    else
      actions = []
      # A Familiar message with nothing to ask gets the phone's own Reply and
      # Mark Read buttons.
      buttons = channel.to_sym == :familiar && device.feature?(:actionable_notifications)
      aps[:category] = "familiar.reply" if buttons
    end

    {
      aps:             aps,
      tag:             payload[:tag],
      url:             payload[:url] || data[:url],
      channel:         channel.to_s,
      conversation_id: data[:conversation_id],
      image:           absolute(payload[:image]),
      actions:         actions.presence,
      answer:          (answer if actions.any?),
      button_actions:  ((payload[:button_actions] || data[:button_actions]) if actions.any?),
    }.compact
  end

  # Badge-only and dismissal pushes. Nothing is shown; the app is told what to
  # take away.
  def quiet(targets, payload, count)
    targets.flat_map { |device|
      sent = []
      if payload[:dismiss] && payload[:tag].present? && device.preference?(:push_badges)
        result = deliver_to(device, background(remove_tags: [payload[:tag]]), push_type: :background)
        # A notification left on a phone is only explained by knowing whether
        # Apple took the removal, and nothing else records it.
        Rails.logger.info(
          "[APP_PUSH] remove #{payload[:tag]} → device #{device.id}: #{result&.status || "failed"} #{result&.reason}".strip,
        )
        sent << result
      end
      if !count.nil? && device.preference?(:push_badges)
        # Not stored: Apple keeps one undelivered push per app, and a waiting
        # alert is worth more than a count the next push will carry anyway.
        sent << deliver_to(device, { aps: { badge: count.to_i } }, expiration: 0)
        sent << deliver_to(device, background(clear_all: true), push_type: :background) if count.to_i.zero?
      end
      sent
    }
  end

  # The unread count changed because something was READ, which a device in a
  # pocket only hears through a push.
  def badge(user, count)
    deliver(user, { data: { count: count } }, channel: :familiar)
  end

  def conversation_read(user, conversation, count)
    targets = devices(user, :familiar)
    targets.each { |device|
      if device.preference?(:push_badges)
        deliver_to(device, background(remove_conversation: conversation.id), push_type: :background)
      end
    }
    quiet(targets, {}, count)
  rescue StandardError => e
    Rails.logger.warn("[APP_PUSH] read for #{user&.username}: #{e.class}: #{e.message}")
  end

  # A sound the app bundles (App/Resources/Sounds), or the system's own.
  def sound_file(name)
    name.present? ? "#{name}.caf" : "default"
  end

  def background(extra)
    { aps: { "content-available": 1 } }.merge(extra)
  end

  def deliver_to(device, payload, push_type: :alert, expiration: nil)
    result = Apns.deliver(
      token:       device.apns_token,
      payload:     payload,
      environment: device.apns_environment,
      push_type:   push_type,
      expiration:  expiration,
      app:         device.app_key,
    )
    device.update(apns_token: nil) if result.dead_token?
    result
  rescue StandardError => e
    Rails.logger.warn("[APP_PUSH] #{device.id}: #{e.class}: #{e.message}")
    nil
  end

  # Widgets on the phone ask again. Coalesced per person: a list edited ten
  # times in a second reloads its widget once, a few seconds later.
  def reload_widgets_later(users)
    Array(users).compact.each { |user|
      next if AppDevice.widget_reachable.where(user_id: user.id).none?

      key = "app_push:widgets:#{user.id}"
      next unless Rails.cache.write(key, true, expires_in: 5.seconds, unless_exist: true)

      AppWidgetReloadWorker.perform_in(5.seconds, user.id)
    }
  end

  # A device with a widget push token (iOS 26 on) has its widgets redrawn
  # directly. A Lists device without one is woken with a silent push instead,
  # since its widgets and long-press menu are all lists, and lists are what
  # changed.
  def reload_widgets(user)
    AppDevice.widget_reachable.where(user_id: user.id).map { |device|
      next unless device.feature?(:widgets)
      next wake_to_reload(device) if device.widget_push_token.blank?

      result = Apns.deliver(
        token:        device.widget_push_token,
        payload:      { aps: { "content-changed": true } },
        environment:  device.apns_environment,
        push_type:    :widgets,
        topic_suffix: "push-type.widgets",
        app:          device.app_key,
      )
      device.update(widget_push_token: nil) if result.dead_token?
      result
    }.compact
  end

  # The Lists app's icon count: how many items are left on the list the app
  # opens to, for each device with it on. A device that turned it off, or
  # opens to something other than a list, is sent 0 once, which clears it.
  def list_badges(user)
    AppDevice.pushable.where(user_id: user.id, app: :lists).find_each { |device|
      list_badge(device)
    }
  end

  # Sent only when the number moved, since every change to any list lands here.
  # A send Apple refused is tried again on the next change.
  def list_badge(device)
    count = list_badge_count(device)
    key = "app_push:list_badge:#{device.id}"
    return if Rails.cache.read(key) == count

    result = deliver_to(device, { aps: { badge: count } }, expiration: 0)
    Rails.cache.write(key, count, expires_in: 1.day) if result&.ok?
    result
  end

  def list_badge_count(device)
    return 0 unless device.feature?(:push) && device.preference?(:list_badge)

    list = AppDevices::ListOpensTo.list(device.user, device.preference(:opens_to))
    list ? ListItem.where(list_id: list.id).count : 0
  end

  def wake_to_reload(device)
    deliver_to(device, background(reload_widgets: true), push_type: :background)
  end

  def absolute(url)
    return if url.blank?
    return url if url.to_s.match?(%r{\Ahttps?://})

    host = Rails.application.routes.default_url_options[:host] || "ardesian.com"
    "https://#{host}#{"/" unless url.to_s.start_with?("/")}#{url}"
  end
end
