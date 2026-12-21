Familiar::Talents.register(
  name:        :share_inventory_item,
  summary:     "Set who can see or change a box in the inventory: the household, one person, or only them.",
  description: <<~TXT,
    Set who else can see or change one of THEIR boxes. Everything inside a box
    follows it, and a box inside another can be kept to fewer people but never
    opened to more than the box it's in.

    `item` is the box, a `#HANDLE` or a name. `who` is "household", one
    person's name (someone in the household, or a contact with an account), or
    "nobody" to keep it to themselves. `access` is "view" to look, "edit" to
    add, change and move things too, "none" to shut that person out, or
    "default" to go back to normal.

    "Keep the gifts box private" is `who: "nobody"`. "Let Sam see the camping
    tote but not change it" is `who: "Sam", access: "view"`. "Everyone but the
    kids can see it" is one call per kid with `access: "none"`. "Share the
    attic like everything else again" is `access: "default"` with no `who`.

    Boxes go by a default until one is set differently, and the default is that
    the household can edit. To change that for all of them at once ("keep my
    boxes private unless I say so"), pass `item: "default"`, `who:
    "household"` and the access.
  TXT
  feature:     :inventory,
  args:        {
    item:   { type: :string, required: true,  description: "The box - a #HANDLE or its name - or \"default\" for every box not set differently" },
    who:    { type: :string, required: false, description: "\"household\", a person's name, or \"nobody\" for only them" },
    access: { type: :string, required: false, description: "view, edit, none or default" },
  },
  confirm:     ->(payload, ctx) {
    who = payload[:who].to_s.strip.downcase
    access = payload[:access].to_s.strip.downcase
    level = { "view" => "viewer", "edit" => "editor", "none" => "hidden" }[access]
    nobody = who.in?(%w[nobody private me] + ["no one", "only me", "just me"])
    said = { "viewer" => "can view", "editor" => "can edit", "hidden" => "no access" }

    if payload[:item].to_s.strip.downcase.in?(%w[default everything all])
      raise "the default is only for the household - set a person on one box" unless nobody || who.in?(["", "household"])

      level = "hidden" if nobody
      raise "say what the household can do: view, edit or none" if level.nil?

      next {
        summary:  "Boxes by default: household #{said[level]}?",
        resolved: { default_level: level, was_named: "Every box not set differently", said: "household #{said[level]}" },
      }
    end

    box = Familiar::Inventory.resolve!(ctx.user, payload[:item], verb: "share")
    raise BoxAccess::Refused, "only #{box.user.first_name} can change who #{box.name} is shared with" if box.user_id != ctx.user.id

    sharing = BoxSharing.new(box)
    resolved = { box_key: box.param_key, was_named: box.name }
    if nobody
      resolved.merge!(change: "only_owner", said: "only you")
    elsif access == "default" && who.blank?
      resolved.merge!(change: "match", said: "same as #{sharing.parent ? sharing.parent.name : "your other boxes"}")
    else
      raise "say what they can do: view, edit, none or default" unless level || access == "default"
      raise "say who: the household, a person's name, or nobody" if who.blank?

      person = (sharing.person_named(who) || raise("nobody called #{payload[:who]} in the household or contacts with an account") if who != "household")
      # The household has no line at all when it has no access. A person has one
      # saying so, since they may be in the household.
      level = nil if person.nil? && level == "hidden"
      sharing.check!(level, user_id: person&.id)
      resolved.merge!(
        change:    "set",
        level:     level,
        person_id: person&.id,
        said:      "#{person ? person.first_name : "household"}: #{said[level] || (person ? "same as household" : "no access")}",
      )
    end

    { summary: "#{box.name}: #{resolved[:said]}?", resolved: resolved }
  },
  label:       ->(payload, _ctx) {
    { title: payload[:was_named].presence || payload[:item].to_s, sub: ("👥 #{payload[:said]}" if payload[:said].present?) }
  },
  # Level 2, like every other edit to the inventory: unticking puts the whole
  # of the box's sharing back as it was.
  level:       2,
  execute:     ->(payload, ctx) {
    if payload[:default_level].present?
      before = { household_box_access: ctx.user.household_box_access }
      ctx.user.update!(household_box_access: payload[:default_level])
      next {
        item:   payload[:was_named],
        said:   payload[:said],
        revert: { op: "updated", model: "HouseholdBoxAccess", id: ctx.user.id, before: before, summary: "put the default sharing back" },
      }
    end

    box = Familiar::Inventory.find!(ctx.user, payload[:box_key])
    raise BoxAccess::Refused, "only #{box.user.first_name} can share #{box.name}" if box.user_id != ctx.user.id

    sharing = BoxSharing.new(box)
    before = sharing.snapshot
    Box.transaction {
      case payload[:change].to_s
      when "only_owner" then sharing.only_owner!
      when "match"      then sharing.match!
      else
        sharing.customize!
        sharing.set!(payload[:level], user_id: payload[:person_id])
      end
    }

    {
      box_key: box.param_key,
      item:    box.name,
      url:     Familiar::AppPages.url_for("/b/#{box.param_key}"),
      said:    payload[:said],
      revert:  { op: "updated", model: "BoxSharing", id: box.param_key, before: before, summary: "put #{box.name}'s sharing back" },
    }
  },
  receipt:     ->(result, _ctx) {
    item = result[:url].present? ? "[#{result[:item]}](#{result[:url]})" : "**#{result[:item]}**"
    "#{item} — #{result[:said]} ✓"
  },
)
