Familiar::Talents.register(
  name:        :ping_device,
  summary:     "Make a phone, iPad or Mac play a loud ping so it can be found, or to get someone's " \
               "attention: \"ping Chelsea\", \"ping my phone\", \"where's my iPad? make it ring\".",
  description: <<~TXT,
    Plays the locate sound out loud on a device, right now, like pinging a
    phone from a watch. An iPhone that allows the app alarms keeps ringing
    until Stop is tapped on it, even on silent. Use for "ping Chelsea", "ping me", "ping my phone", "I
    can't find my iPad", "make Rocco's phone ring".

    `who` is whose device: "me" for their own, or the first name of someone in
    the household. "Ping Chelsea" with nothing else said is Chelsea's phone.

    `device` is what to ring. Leave it out for a phone. When they name
    something else, pass what they named.

    It carries no words. Each call rings once more, so call it once per ask.

    If it comes back refused, say why as given: nothing rang.
  TXT
  args:        {
    who:    { type: :string, required: false, default: "me", description: "\"me\" for their own device, or the first name of someone in the household" },
    device: { type: :enum, required: false, default: "phone", values: [*LocatePing::DEVICES.keys.map(&:to_s), "watch"], description: "Which device to ring. A phone unless they named another." },
  },
  confirm:     ->(payload, ctx) {
    who = payload[:who].presence || "me"
    kind = payload[:device].presence || "phone"
    person = ctx.resolve_household_user(who)
    raise "I'm not sure who #{who} is" if person.nil?

    # Ringing somebody else's phone is reaching them, the same as a message.
    if person != ctx.user && !Familiar::Features.enabled?(ctx.user, :relay)
      raise "#{Familiar::Features.label_for(:relay)} isn't switched on for them"
    end

    LocatePing.check!(from: ctx.user, to: person, kind: kind)
    whose = person == ctx.user ? "your" : "#{person.first_name}'s"
    target = "#{whose} #{LocatePing::DEVICES.fetch(kind.to_sym)}"
    { summary: "Ping #{target}?", resolved: { to_user_id: person.id, device: kind, target: target } }
  },
  label:       ->(payload, _ctx) { "Ping #{payload[:target]}" },
  execute:     ->(payload, ctx) {
    person = User.find(payload[:to_user_id])
    LocatePing.send!(from: ctx.user, to: person, kind: payload[:device])
    { target: payload[:target] }
  },
  # Asked for because something is lost right now; a checkbox would only be in
  # the way, and Stop on the device ends it.
  auto:        true,
  receipt:     ->(result, _ctx) { "Pinged #{result[:target]} 🔔" },
)
