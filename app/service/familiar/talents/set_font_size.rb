Familiar::Talents.register(
  name:        :set_font_size,
  summary:     "Make the chat text bigger, smaller, or back to normal.",
  description: <<~TXT,
    Change how big the text in this chat renders for them. Use it when they
    say the text is too small or too hard to read, ask you to make it bigger,
    or want it back to normal - "bump the font", "that's too big", "can you
    make this easier to read", "put it back".

    `direction` is the usual shape: "bigger" or "smaller" nudges one step from
    wherever they are, "reset" returns to the default. Use `percent` only when
    they name a size outright ("set it to 150%").

    It applies immediately to the screen they asked from, and it sticks. The floor
    is 60 and the ceiling is 200; asking past either just lands on it, so say
    where it ended up rather than promising more.
  TXT
  args:        {
    direction: {
      type:        :enum,
      required:    false,
      values:      %i[bigger smaller reset],
      description: "Nudge one step, or go back to the default",
    },
    percent:   {
      type:        :integer,
      required:    false,
      description: "Exact size as a percentage of default (60-200). Only when they name a number.",
    },
  },
  # Level 1: a display preference is instant, visible the moment it lands, and
  # undone by saying "smaller". A checkbox for it would be a toll on the one
  # thing they can already see the result of.
  level:       1,
  confirm:     ->(payload, ctx) {
    # The size is per device, so it's the one the asking message came from.
    # Nil (a message from somewhere with no device) sets the account's size.
    asked   = ctx.conversation && ctx.conversation.messages.outbound.order(:created_at).last
    device  = asked&.metadata.to_h["device"]
    current = ctx.user.familiar_font_scale(device)
    step    = User::FONT_SCALE_STEP

    wanted = if payload[:percent].present?
      payload[:percent].to_i
    else
      case payload[:direction].to_s
      when "bigger"  then current + step
      when "smaller" then current - step
      when "reset"   then 100
      else raise "say bigger, smaller, reset, or a percent"
      end
    end

    scale = wanted.clamp(User::FONT_SCALE_RANGE.min, User::FONT_SCALE_RANGE.max)
    # Already at the end of the range and asked for more. Worth its own answer:
    # "done" on a change that didn't happen is the reading they'd have to
    # discover by squinting at unchanged text.
    pinned = scale == current && wanted != current

    {
      summary:  "Set the text size to #{scale}%?",
      resolved: { scale: scale, pinned: pinned, device: device },
    }
  },
  label:       ->(payload, _ctx) {
    { title: "Text size #{payload[:scale]}%", sub: nil }
  },
  execute:     ->(payload, ctx) {
    device = payload[:device].presence
    scale = ctx.user.set_familiar_size(:font_scale, payload[:scale], device: device)
    ctx.user.save!
    # The page is already open, so push it rather than waiting for a reload.
    # Each open page applies it only if it's the device it was meant for.
    MonitorChannel.broadcast_to(ctx.user, {
      id:      :familiar,
      channel: :familiar,
      data:    { kind: :font_scale, scale: scale, device: device },
    })
    { scale: scale, pinned: payload[:pinned] }
  },
  receipt:     ->(result, _ctx) {
    return "Text is already as #{result[:scale] >= User::FONT_SCALE_RANGE.max ? "big" : "small"} as it goes (#{result[:scale]}%)" if result[:pinned]

    "Text size → #{result[:scale]}%"
  },
)
