# WebPushNotifications.send_to(User.me, { title: "Hello, World", body: "This is a message from Incantation" })
# WebPushNotifications.send_to(User.me, { title: "Hello" }, channel: :whisper)
# WebPushNotifications.broadcast_to_channel([user1, user2], { title: "Hello" }, channel: :whisper)
# WebPushNotifications.send_to_whisper({ title: "Fed!" }) # sends to all whisper subscribers
# WebPushNotifications.send_to_whisper({ title: "Fed!", users: [user1] }) # sends to specific users
module WebPushNotifications
  module_function

  # Everything this app pushes is somebody waiting on it: a message from their
  # companion, a summons, a reminder coming due, the cat wanting feeding. None
  # of it is background sync, and none of it is worth holding back.
  #
  # The gem's default is `Urgency: normal` and nothing overrode it. Every
  # endpoint here is `web.push.apple.com`, and a non-high urgency is an
  # explicit hint that the push may be held until the device next wakes on its
  # own — which is why a message can be written, broadcast, and sitting in the
  # thread for minutes before the phone buzzes about it. It is invisible from
  # this end: the send succeeded, immediately, long before anyone was told.
  #
  # The cost is battery, knowingly. A companion that answers you in a minute
  # and a half is not a companion.
  URGENCY = "high".freeze

  # A push service that accepts the connection and then never answers used to
  # hold the thread indefinitely, and these sends are SERIAL: one stuck device
  # delays every other device on the account behind it. Generous, but finite.
  OPEN_TIMEOUT = 5
  READ_TIMEOUT = 10

  # Push to EVERY registered device on the channel, not just the newest one.
  #
  # It used to send to `primary_push_sub` alone — the most recently registered
  # subscription — which meant a person with a phone and a desktop PWA got their
  # notifications on exactly one of them, whichever they had most recently
  # opened. Opening Familiar on the Mac silently took the phone off the list, and
  # relay messages stopped arriving on the device that actually goes everywhere
  # with them.
  #
  # `subscriptions:` narrows the fan-out. MessageNotifier uses it to drop the
  # device that's already looking at the thread while still reaching the others,
  # which is the whole point of presence: mute the screen you're reading, not
  # the phone in your pocket.
  def send_to(user, payload={}, channel: :speak, subscriptions: nil)
    return "Failed to push - user not found" if user.blank?

    ::Dispel::Devices.one_way(:push, "the notification")

    # The phone app first: it is the one surface that can take a silent count
    # or a dismissal, which the web half below has to refuse.
    native = native_push(user, payload, channel)
    return puts("\e[33m[WEBPUSH][#{user.username}] #{payload.inspect}\e[0m") if Rails.env.development?

    # Every subscription is created with `userVisibleOnly: true`, a promise that
    # each push puts something on screen. WebKit enforces it: a worker that
    # takes a push and shows nothing gets its SUBSCRIPTION revoked after a few,
    # and that install hears nothing until it is opened again. A badge-only
    # count or a tag dismissal is exactly that kind of push, so nothing without
    # a title or body leaves here. The count still rides along on the pushes
    # that do show something.
    payload = payload.deep_symbolize_keys
    sent_natively = native.any? { |result| result&.ok? }
    if payload[:title].blank? && payload[:body].blank?
      return sent_natively ? "Push success" : "Failed to push - nothing to show"
    end

    subs = (subscriptions || user.all_push_subs_for_channel(channel)).select(&:pushable?)
    subs = [] if AppPush.replaces_web_push?(user, channel)
    return "Push success" if subs.empty? && sent_natively

    # Every caller throws this return value away, so a channel with no usable
    # subscription goes silent and NOTHING says so. An expiry disables that
    # subscription below (registered_at: nil) and from then on it's a no-op
    # until the person happens to open the app and re-register - which reads,
    # from the outside, as notifications having simply stopped working. This is
    # the one line that makes that state findable in the log.
    if subs.empty?
      Rails.logger.warn("[WEBPUSH] dropped #{channel} push for #{user.username} - no registered subscription")
      return "Failed to push - push_sub not set up"
    end

    # example payload = {
    #   title: "Ardesian",
    #   body: "You have a new message!",
    #   count: 16,
    #   icon: "https://via.placeholder.com/100",
    #   url: "https://google.com"
    # }

    message = format_payload(user, payload, channel).to_json
    # One device failing must not cost the others their notification, so each
    # send is isolated. A dead subscription is retired on the spot.
    results = subs.map { |sub| deliver_push(user, sub, message, channel) }

    results.include?("Push success") ? "Push success" : results.first
  end

  # Never lets the app half cost the web half its notification.
  def native_push(user, payload, channel)
    Array(AppPush.deliver(user, payload, channel: channel))
  rescue StandardError => e
    Rails.logger.warn("[APP_PUSH] #{channel} push for #{user.username}: #{e.class}: #{e.message}")
    []
  end

  def deliver_push(user, push_sub, message, channel)
    WebPush.payload_send(
      message:      message,
      endpoint:     push_sub.endpoint,
      p256dh:       push_sub.p256dh,
      auth:         push_sub.auth,
      urgency:      URGENCY,
      open_timeout: OPEN_TIMEOUT,
      read_timeout: READ_TIMEOUT,
      vapid:        {
        subject:     "mailto:rocco@ardesian.com",
        public_key:  ENV.fetch("PORTFOLIO_VAPID_PUB", nil),
        private_key: ENV.fetch("PORTFOLIO_VAPID_SEC", nil),
      },
    )
    "Push success"
  # A timeout says nothing about whether the subscription is still good, so it
  # is NOT retired — that's reserved for the push service telling us it's gone.
  # Left unrescued it would take the whole fan-out, and with it the turn that
  # was only trying to say a notification had been sent.
  # Net::OpenTimeout and Net::ReadTimeout are both Timeout::Error.
  rescue Timeout::Error => e
    Rails.logger.warn("[WEBPUSH] timed out for #{user.username} (#{channel}): #{e.class}")
    "Failed to push - timed out"
  rescue SocketError, SystemCallError, OpenSSL::SSL::SSLError, IOError => e
    Rails.logger.warn("[WEBPUSH] unreachable for #{user.username} (#{channel}): #{e.class}: #{e.message}")
    "Failed to push - unreachable"
  rescue WebPush::ExpiredSubscription, WebPush::InvalidSubscription => e
    # Subscription is no longer valid (410 Gone or 404 Not Found)
    # Mark it as unregistered so we don't keep trying
    SlackNotifier.notify("[WEBPUSH] Subscription expired for #{user.username} (#{channel}): #{e.class}", user: user)
    push_sub.update(registered_at: nil, retired_at: Time.current)
    "Failed to push - subscription expired"
  rescue WebPush::Unauthorized => e
    SlackNotifier.notify("[WEBPUSH] Unauthorized for #{user.username} (#{channel}): #{e.message}", user: user)
    "Failed to push - (WebPush Error) [#{e.class}] #{e}"
  rescue WebPush::ResponseError => e
    SlackNotifier.notify("[WEBPUSH] Error for #{user.username} (#{channel}): [#{e.class}] #{e.message}", user: user)
    "Failed to push - (WebPush Error) [#{e.class}] #{e}"
  end

  def user_counts(user)
    user.summonses.unanswered.reload.count
  end

  def format_payload(user, payload, channel)
    extra_data = payload.deep_symbolize_keys!.slice!(*payload_keys)

    extra_data[:count] ||= user_counts(user) if channel.to_sym == :speak

    payload[:data] ||= {}
    payload[:data].merge!(extra_data)

    payload.compact_blank
  end

  def payload_keys
    # https://developer.mozilla.org/en-US/docs/Web/API/notification
    [
      :title,
      # Visual Options
      :body, # <String>
      :icon, # <URL String>
      :image, # <URL String>
      :badge, # <URL String>
      :vibrate, # <Array of Integers>
      :sound, # <URL String>
      :dir, # <String of [auto | ltr | rtl]>
      # Behavioral Options
      :tag, # <String>
      :data, # <Anything>
      :requireInteraction, # <boolean>
      :renotify, # <Boolean>
      :silent, # <Boolean>
      :dismiss, # <Boolean> - used to dismiss notifications by tag
      # Both Visual & Behavioral Options
      :actions, # <Array of Strings> or <[{ action: "", title: "", icon: "" }]>
      # Information Option. No visual effect.
      :timestamp, # <Long>
    ]
  end

  # Broadcast to multiple users on a specific channel
  def broadcast_to_channel(users, payload={}, channel:)
    subscriptions = payload.delete(:subscriptions)
    Array.wrap(users).map { |user|
      send_to(user, payload, channel: channel, subscriptions: subscriptions)
    }
  end

  # Convenience method for Whisper notifications - sends to all whisper subscribers by default
  def send_to_whisper(payload={})
    payload = { title: payload } if payload.is_a?(::String)
    payload = payload.deep_symbolize_keys
    payload[:icon] ||= "/whisper_favicon/whisper-detail.png"

    users = payload.delete(:users) || all_whisper_subscribers
    broadcast_to_channel(users, payload, channel: :whisper)
  end

  def all_whisper_subscribers
    web = User.joins(:push_subs).where(user_push_subscriptions: { channel: :whisper })
    web = web.where.not(user_push_subscriptions: { registered_at: nil })
    with_app_devices(web, :whisper)
  end

  # A person reached only through a phone app is still a subscriber, but only
  # through an app that hears the channel: someone with nothing but the Agenda
  # app is not a Whisper or Familiar subscriber.
  def with_app_devices(web, channel)
    reachable = AppDevice.pushable.select { |device|
      device.feature?(:push) && device.push_channel?(channel)
    }
    User.where(id: web.select(:id)).or(User.where(id: reachable.map(&:user_id)))
  end

  # Convenience method for Familiar notifications — sends to all subscribers
  # by default; pass `users:` to scope down.
  def send_to_familiar(payload={})
    payload = { title: payload } if payload.is_a?(::String)
    payload = payload.deep_symbolize_keys
    payload[:icon] ||= "/byte_favicon/byte-detail.png"
    payload[:data] ||= {}
    payload[:data][:url] ||= "/familiar"

    users = payload.delete(:users) || all_familiar_subscribers
    broadcast_to_channel(users, payload, channel: :familiar)
  end

  def all_familiar_subscribers
    web = User.joins(:push_subs).where(user_push_subscriptions: { channel: :familiar })
    web = web.where.not(user_push_subscriptions: { registered_at: nil })
    with_app_devices(web, :familiar)
  end
end
