# Sounds a person's device out loud so it can be found, the way a watch pings
# its phone.
#
# One push does both halves. The alert plays the ping by itself, and the same
# push wakes the app, which on an iPhone rings it again as an alarm: a
# notification is quiet on silent, and goes to the wrist instead when a watch
# is worn, while an alarm sounds from the phone either way.
module LocatePing
  SOUND = :locate_ping
  TAG = "locate-ping".freeze
  # The kinds of device a ping can ask for, by AppDevice#battery_key.
  DEVICES = { phone: "phone", ipad: "iPad", mac: "Mac" }.freeze
  # A device with no signal is given this long to come back. Later than that,
  # nobody is still standing there listening for it.
  KEEP_FOR = 2.minutes

  class Refused < StandardError; end

  module_function

  # The devices of that kind that can be heard: signed in to the Familiar app,
  # with a push token, and allowed to make a sound. Whether notifications are
  # switched on in its settings doesn't matter, since a ping is asked for by
  # name.
  def devices(user, kind)
    AppDevice.pushable.where(user: user, app: :familiar).select { |device|
      device.battery_key == kind.to_sym && audible?(device)
    }
  end

  def audible?(device)
    [:push, :alarms].any? { |key| device.permission(key) == :granted }
  end

  # Raises with why, in words to pass on, when there is nothing to ping.
  def check!(from:, to:, kind: :phone)
    whose = from == to ? "your" : "#{to.first_name}'s"
    noun = DEVICES[kind.to_sym]
    raise Refused, "only a phone, an iPad or a Mac can be pinged, not a #{kind}" if noun.nil?
    return if devices(to, kind).any?

    signed_in = AppDevice.pushable.where(user: to, app: :familiar).any? { |device|
      device.battery_key == kind.to_sym
    }
    raise Refused, "notifications aren't allowed for the Familiar app on #{whose} #{noun}" if signed_in

    raise Refused, "#{whose} #{noun} isn't signed in to the Familiar app"
  end

  def send!(from:, to:, kind: :phone)
    check!(from: from, to: to, kind: kind)
    ::Dispel::Devices.one_way(:push, "the ping")
    results = devices(to, kind).map { |device|
      AppPush.deliver_to(device, payload(from, to, kind), expiration: KEEP_FOR.from_now)
    }
    raise Refused, "Apple wouldn't deliver the ping" if results.none? { |result| result&.ok? }

    results
  end

  def payload(from, to, kind)
    noun = DEVICES.fetch(kind.to_sym)
    title = from == to ? "Here's your #{noun}" : "#{from.first_name} is pinging your #{noun}"
    {
      aps:         {
        alert:                { title: title },
        sound:                AppPush.sound_file(SOUND),
        "content-available":  1,
        "mutable-content":    1,
        "interruption-level": "time-sensitive",
      },
      tag:         TAG,
      locate_ping: title,
    }
  end
end
