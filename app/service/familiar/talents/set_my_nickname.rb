# What other people see them called: on calendars, invites and guest lists.
Familiar::Talents.register(
  name:        :set_my_nickname,
  summary:     "Change the name other people see THEM by on shared calendars and invites.",
  description: <<~TXT,
    Set their own nickname, the name everyone sharing a calendar with them
    sees: "have people see me as Rocky", "change my nickname to Mum", "stop
    showing my nickname".

    `nickname` is the name exactly as they want it, or "none" to clear it.
    Anyone who has given them a name of their own keeps seeing that one.
  TXT
  feature:     :agenda,
  args:        {
    nickname: { type: :string, required: true, description: "The name as they want it shown, or 'none' to clear it" },
  },
  level:       2,
  confirm:     ->(payload, _ctx) {
    name = payload[:nickname].to_s.squish
    raise "no nickname to set" if name.blank?

    clear = name.casecmp?("none")
    { summary: clear ? "Clear your nickname?" : "Show you as #{name}?", resolved: { nickname: clear ? "none" : name } }
  },
  label:       ->(payload, _ctx) { { title: "Nickname", sub: payload[:nickname].to_s } },
  execute:     ->(payload, ctx) {
    name = payload[:nickname].to_s
    ctx.user.update!(nickname: name == "none" ? nil : name)
    { nickname: ctx.user.nickname }
  },
  receipt:     ->(result, _ctx) { result[:nickname] ? "People see you as **#{result[:nickname]}** ✓" : "Nickname cleared ✓" },
)
