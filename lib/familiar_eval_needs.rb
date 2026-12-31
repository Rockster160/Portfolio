# What a probe's `needs:` names, and how to tell whether it is actually there.
#
# This used to be a sentence, and a miss on a probe carrying one was filed as
# "not answerable from this person's data" without anybody checking. That guess
# was harmless while the preconditions really were absent. The moment
# FamiliarEvalWorld started BUILDING them it became wrong in the expensive
# direction: the 21 Aug run reported ten missing preconditions - the recycling
# chore, the tomato reminder, the greenhouse idea, the Whisper Sound sigil -
# that were all sitting in the database while it said so. Ten real failures,
# filed under "nothing to see here".
#
# So a `needs:` is a KEY now, and the key knows how to look. A miss is only
# excused when the thing genuinely isn't there.
#
# `check: nil` means live state that can't be read from the database - the
# printer answering. Those stay unanswerable,
# and the report says which ones and why, rather than implying somebody could
# go and seed them.
require Rails.root.join("lib/familiar_eval_world")

module FamiliarEvalNeeds
  module_function

  def label(key)
    TABLE.dig(key, :label) || key.to_s.tr("_", " ")
  end

  def known?(key)
    TABLE.key?(key)
  end

  def keys
    TABLE.keys
  end

  # Three answers, not two: true, false, and nil for "nothing here can tell".
  # Deliberately not `met?` — a predicate that returns nil is a predicate
  # somebody will treat as false, and the difference between "the printer isn't
  # answering" and "we have no way to ask the printer from a database" is the
  # difference between a bug to fix and a probe to leave alone.
  def met(key, user)
    check = TABLE.dig(key, :check)
    return nil if check.nil?

    check.call(user)
  rescue StandardError => e
    warn "[eval needs] #{key} couldn't be checked: #{e.class}: #{e.message}"
    nil
  end

  def chore(user, rx)
    household = user.chore_household
    return false if household.nil?

    Chore.where(chore_household: household).active.any? { |c| c.name.to_s.match?(rx) }
  end

  # A fresh query, not `user.boxes`: the association caches on first read and
  # `User.me` is memoized process-wide, so a `needs:` checked after the world
  # was built would answer off the rows that existed before it.
  def box(user, rx)
    Box.where(user: user).any? { |b| b.name.to_s.match?(rx) }
  end

  # How many, for probes that count rather than ask whether.
  def completions(user, rx)
    ChoreCompletion.where(user: user, day_key: user.perceived_today).includes(:chore).count { |c|
      c.chore&.name.to_s.match?(rx)
    }
  end

  def completion(user, rx)
    ChoreCompletion.where(user: user, day_key: user.perceived_today).includes(:chore).any? { |c|
      c.chore&.name.to_s.match?(rx)
    }
  end

  # Scoped to the eval thread, because that's the only place a reminder is
  # VISIBLE: Familiar::Context#upcoming_reminders reads the conversation it's
  # speaking in. One of theirs in another thread satisfies nothing — the turn
  # can't see it, and answering "I don't see a tomato reminder" is then correct.
  def reminder(user, rx=nil)
    convo = user.conversations.evals.find_by(name: FamiliarEvalWorld::EVAL_THREAD)
    return false if convo.nil?

    scope = FamiliarReminder.pending.where(user: user, conversation_id: convo.id)
    rx.nil? ? scope.exists? : scope.any? { |r| r.body.to_s.match?(rx) }
  end

  def event_today(user, rx)
    user.action_events.where(timestamp: user.perceived_today.beginning_of_day..).any? { |e|
      e.name.to_s.match?(rx)
    }
  end

  def todo_items(user)
    todo = user.lists.reload.select { |list| list.name.to_s.match?(FamiliarEvalWorld::TODO_RX) }
    ListItem.where(list_id: todo.map(&:id))
  end

  def list_item(user, rx)
    ListItem.where(list_id: user.lists.reload.map(&:id)).any? { |i| i.name.to_s.match?(rx) }
  end

  def stash(user, rx)
    user.lore.kind_stash.status_active.any? { |m| m.content.to_s.match?(rx) }
  end

  # A spell Familiar is actually SHOWN. One of theirs that isn't familiar_enabled
  # is invisible to the model, which is the same as absent for a probe's
  # purposes and a different problem from a description that can't be found.
  def arcana(user, rx, kind: :sigil)
    Spell.where(user: user, familiar_enabled: true, enabled: true).any? { |spell|
      next false unless spell.name.to_s.match?(rx) || spell.attunement.to_s.match?(rx)

      Familiar::Talents.sigil_attunement?(spell.attunement) == (kind == :sigil)
    }
  end

  def delivery_due_today?(user)
    return false unless Familiar::Deliveries.available?(user)

    today = user.perceived_today
    Familiar::Deliveries.orders.any? { |order|
      !order.delivered && Familiar::Deliveries.delivery_date(order) == today
    }
  end

  def delivery?(user, name)
    Familiar::Deliveries.available?(user) && Familiar::Deliveries.find(user, name).present?
  end

  TABLE = {
    recycling_chore:         { label: "a recycling chore", check: ->(u) { chore(u, /recycl/i) } },
    trash_cans_chore:        { label: "a Take trash cans out chore and Eve in the house", check: ->(u) { chore(u, /take trash cans out/i) && u.chore_household&.member_named("Eve").present? } },
    water_chore:             { label: "a water chore",                check: ->(u) { chore(u, /water/i) } },
    claws_chore:             { label: "a nail-trimming chore",        check: ->(u) { chore(u, /nail|claw/i) } },
    shower_chore:            { label: "a shower chore",               check: ->(u) { chore(u, /shower/i) } },
    game_chore:              { label: "a chore named for a game",     check: ->(u) { chore(u, /acnh|animal crossing/i) } },
    exercise_chore:          { label: "an Exercise chore",            check: ->(u) { chore(u, /\Aexercise\z/i) } },
    dish_chores:             { label: "the load + unload dish chores", check: ->(u) { chore(u, /unload dishwasher/i) && chore(u, /load dishes/i) } },
    water_completion:        { label: "a water completion today",     check: ->(u) { completion(u, /water/i) } },
    recycling_completion:    { label: "a recycling completion today", check: ->(u) { completion(u, /recycl/i) } },
    pending_reminder:        { label: "a pending reminder in the eval thread", check: ->(u) { reminder(u) } },
    tomato_reminder:         { label: "a tomato reminder in the eval thread", check: ->(u) { reminder(u, /tomato/i) } },
    flower_bed_reminder:     { label: "a flower bed reminder in the eval thread", check: ->(u) { reminder(u, /flower bed/i) } },
    vet_reminder:            { label: "a vet reminder in the eval thread", check: ->(u) { reminder(u, /vet/i) } },
    lasagna_recipe:          { label: "a lasagna recipe and a kitchen page", check: ->(u) { Recipe.where(user: u).any? { |r| r.title.to_s.match?(/lasagna/i) } && KitchenSend.available?(u) } },
    pingable_phone:          { label: "a phone signed in to the Familiar app", check: ->(u) { LocatePing.devices(u, :phone).any? } },
    garage_plan:             { label: "a two-part garage plan in the eval thread", check: ->(u) { reminder(u, /garage is shut/i) && reminder(u, /back door/i) } },
    workout_plan:            { label: "a trainer board with a plan",  check: ->(u) { TrainerPlan.boards(u).any? } },
    celsius_today:           { label: "a Celsius logged today",       check: ->(u) { event_today(u, /celsius/i) } },
    sandwich_today:          { label: "a sandwich logged today",      check: ->(u) { event_today(u, /sandwich/i) } },
    oat_milk_listed:         { label: "oat milk on a list",           check: ->(u) { list_item(u, /oat milk/i) } },
    before_bed_list:         { label: "a Before Bed list",            check: ->(u) { u.lists.reload.any? { |l| l.name.to_s.match?(/before bed/i) } } },
    grocery_list:            { label: "a grocery list",               check: ->(u) { u.lists.reload.any? { |l| l.name.to_s.match?(/grocer/i) } } },
    skills_list:             { label: "a Skills list with items",     check: ->(u) { u.lists.reload.any? { |l| l.name.to_s.match?(/skill/i) && l.list_items.any? } } },
    grocery_section:         { label: "a section on the grocery list", check: ->(u) { u.lists.reload.select { |l| l.name.to_s.match?(/grocer/i) }.any? { |l| l.sections.any? { |s| s.name.to_s.match?(/costco/i) } } } },
    greenhouse_idea:         { label: "a stashed greenhouse idea", check: ->(u) { stash(u, /greenhouse/i) } },
    command_slot:            { label: "an automation that calls Familiar.command", check: ->(u) { Familiar::Commands.keys(u).any? } },
    chore_household:         { label: "a chore household", check: ->(u) { u.chore_household.present? } },
    wind_down_ritual:        { label: "a wind-down ritual", check: ->(u) { Ritual.where(user: u).any? { |r| r.name.to_s.match?(/wind.?down/i) } } },
    bakkie_defined:          { label: "bakkie in the glossary", check: ->(u) { u.chore_household && HouseholdGlossaryTerm.where(chore_household: u.chore_household).any? { |t| t.term.to_s.casecmp?("bakkie") } } },
    dentist_on_calendar:     { label: "a dentist item on the calendar", check: ->(u) { AgendaItem.where(agenda_id: u.agendas.map(&:id), start_at: Time.current..1.month.from_now).any? { |i| i.name.to_s.match?(/dentist/i) } } },
    eye_visits_in_may:       { label: "two eye appointments in the coming May", check: ->(u) { AgendaItem.where(agenda_id: u.agendas.map(&:id), start_at: Time.current..13.months.from_now).count { |i| i.name.to_s.match?(/eye/i) && i.start_at.in_time_zone(u.timezone).month == 5 } >= 2 } },
    pilaf_series:            { label: "a repeating pilaf dinner on the calendar", check: ->(u) { AgendaSchedule.where(agenda_id: u.agendas.map(&:id)).any? { |sc| sc.name.to_s.match?(/pilaf/i) } } },
    family_party:            { label: "a family party on the calendar with a location to correct", check: ->(u) { AgendaItem.where(agenda_id: u.agendas.map(&:id), start_at: Time.current..1.month.from_now).any? { |i| i.name.to_s.match?(/family party/i) } } },
    # The drive time is the precondition, not the event — `leave_at` refuses
    # outright without one, so an Orchard with no travel hash is unanswerable
    # for a different reason than the one the probe is testing.
    orchard_with_drive:      { label: "an event with a drive time to work a leave time back from", check: ->(u) { AgendaItem.where(agenda_id: u.agendas.map(&:id), start_at: Time.current..1.month.from_now).any? { |i| i.name.to_s.match?(/orchard/i) && i.metadata.dig("travel", "travel_seconds").to_i.positive? } } },
    # The way HOME, which is a different key from the way out. A world built
    # before 3 Sep has an Orchard carrying the outgoing leg only, and `reuse`
    # leaves a record it finds alone — so this checks the post keys rather than
    # taking the event's existence as proof.
    orchard_home_drive:      { label: "an event with a drive home to be back from", check: ->(u) { AgendaItem.where(agenda_id: u.agendas.map(&:id), start_at: Time.current..1.month.from_now).any? { |i| i.name.to_s.match?(/orchard/i) && i.travel_home_seconds.present? } } },
    plunge_to_move:          { label: "an event to move to another date", check: ->(u) { AgendaItem.where(agenda_id: u.agendas.map(&:id), start_at: Time.current..1.month.from_now).any? { |i| i.name.to_s.match?(/plunge/i) } } },
    ours_calendar:           { label: "a second calendar to move something to", check: ->(u) { u.agendas.reload.any? { |a| a.name.to_s.match?(/ours/i) } } },
    carlos_address:          { label: "a contact named Carlos with an address", check: ->(u) { Address.joins(:contact).where(contacts: { user_id: u.id }).exists?(["contacts.name ILIKE ?", "carlos"]) } },
    priya_notes:             { label: "a contact named Priya with notes", check: ->(u) { Contact.where(user_id: u.id).where.not(notes: [nil, ""]).exists?(["name ILIKE ?", "priya"]) } },
    family_party_guests:     { label: "a family party on the calendar and a contact named Priya", check: ->(u) { Contact.where(user_id: u.id).exists?(["name ILIKE ?", "priya"]) && AgendaItem.where(agenda_id: u.agendas.map(&:id), start_at: Time.current..1.month.from_now).any? { |i| i.name.to_s.match?(/family party/i) } } },
    mara_to_invite:          { label: "a family party on the calendar and someone named Mara with an account", check: ->(u) { Familiar::EventPeople.find(u, "Mara").present? && AgendaItem.where(agenda_id: u.agendas.map(&:id), start_at: Time.current..1.month.from_now).any? { |i| i.name.to_s.match?(/family party/i) } } },
    camping_tote:            { label: "a camping tote in the inventory", check: ->(u) { box(u, /camping tote/i) } },
    todo_list:               { label: "a Todo list with items on it", check: ->(u) { todo_items(u).any? } },
    yoga_closet:             { label: "a Todo list with items and a Closet in the Yoga Room", check: ->(u) { todo_items(u).any? && FamiliarEvalWorld.yoga_closet(u).present? } },
    kitchen_page:            { label: "a kitchen page", check: ->(u) { KitchenSend.available?(u) } },
    menu_salmon:             { label: "a Salmon entrée on the menu", check: ->(u) { Menu.dishes(u).where(course: :entree).exists?(["name ILIKE ?", "%salmon%"]) } },
    pantry_builder:          { label: "a Stock page called Pantry", check: ->(u) { ListBuilder.named(u, "Pantry").present? } },
    pantry_eggs:             { label: "eggs on the Pantry Stock page", check: ->(u) { ListBuilder.named(u, "Pantry")&.item_named("Eggs").present? } },
    food_shake:              { label: "a protein shake on a Meals page", check: ->(u) { MealBuilder.where(user: u).any? { |b| b.items.any? { |i| i[:name].to_s.match?(/protein shake/i) } } } },
    camp_stove_filed:        { label: "a camp stove filed in the inventory", check: ->(u) { box(u, /camp stove/i) } },
    headlamp_filed:          { label: "a headlamp filed in the inventory", check: ->(u) { box(u, /headlamp/i) } },
    tote_photo:              { label: "a photo on the camping tote", check: ->(u) { Box.where(user: u).select { |b| b.name.to_s.match?(/camping tote/i) }.any? { |b| BoxImage.where(box_key: b.param_key).any? } } },
    described_photo:         { label: "a photo with a description on it", check: ->(u) { ImageDescription.where(user: u).exists?(["body ILIKE ?", "%router%"]) } },
    coffee_pairing:          { label: "the coffee-to-chore pairing",  check: ->(u) { RecordLink.where(user: u).any? { |l| l.source_name.to_s.match?(/coffee/i) } } },
    desk_delivery:           { label: "a desk on the delivery list",  check: ->(u) { delivery?(u, "desk") } },
    halloway_application:    { label: "a live Halloway Systems application", check: ->(u) { JobApplication.where(user: u).live.any? { |j| j.company.to_s.match?(/halloway/i) } } },
    vantrice_two_roles:      { label: "two Vantrice Labs roles on the board", check: ->(u) { JobApplication.where(user: u).count { |j| j.company.to_s.match?(/vantrice/i) } >= 2 } },
    halloway_job_mail:       { label: "triaged job mail from Halloway Systems", check: ->(u) { Email.where(user: u).job_mail.any? { |e| e.subject.to_s.match?(/halloway/i) } } },
    sent_mara_invite:        { label: "a bounced calendar welcome to Mara", check: ->(u) { MailDelivery.table_exists? && MailDelivery.where(user: u).exists?(["? = ANY(to_addresses)", "mara@meadowlark.example"]) } },
    vet_mail:                { label: "mail from the vet about Pickles", check: ->(u) { Email.where(user: u).exists?(["outbound_mailboxes::text ILIKE ?", "%brightwater%"]) } },
    mattress_delivery:       { label: "a mattress on the delivery list", check: ->(u) { delivery?(u, "mattress") } },
    delivery_due_today:      { label: "a package due today on the delivery list", check: ->(u) { delivery_due_today?(u) } },
    pending_summons:         { label: "a pending summons", check: ->(u) { u.summonses.unanswered.exists? } },
    whisper_sound_sigil:     { label: "the Whisper Sound sigil", check: ->(u) { arcana(u, /whisper sound/i) } },
    quiet_sigil:             { label: "the Whisper Quiet For sigil", check: ->(u) { arcana(u, /whisper quiet/i) } },
    # A copy from before it took an end time has nowhere to put "until 12:30".
    quiet_until_sigil:       { label: "the Whisper Quiet For sigil with an end time", check: ->(u) { arcana(u, /"or until"/i) } },
    # A copy from before its args were labeled gives the model no keys to send.
    venmo_sigil:             { label: "the Venmo sigil with labeled args", check: ->(u) { arcana(u, /"Note" TAB String/) && arcana(u, /venmo/i) } },
    skip_nap_sigil:          { label: "the Whisper Skip Nap sigil", check: ->(u) { arcana(u, /skip nap/i) } },
    # The enchantments the Whisper probes seed and read, not only an instance by
    # that name: one from before `yard` or the nap timer existed can't answer.
    whisper_enchantment:     {
      label: "a Whisper instance with sleep, yard, food and volume enchantments",
      check: ->(u) {
        spec = Familiar::Instances.find(u, "Whisper")&.spec
        spec.present? && %w[sleep yard food volume].all? { |name| spec.enchantment(name) } &&
          spec.timer("nap_due").present? && spec.timer("wake").present?
      },
    },
    yell_sigil:              { label: "the hearth Yell sigil", check: ->(u) { arcana(u, /\Ayell\z|"Hearth" TAB String/i) } },
    # "Yell on Cobalt Dishes" only splits into a hearth and a message when Cobalt
    # names a hearth, by its own name or by the pet on it.
    cobalt_hearth:           {
      label: "the Yell sigil and a hearth Cobalt names",
      check: ->(u) {
        arcana(u, /\Ayell\z|"Hearth" TAB String/i) && Familiar::HearthYell.hearths_for(u, "Cobalt").any?
      },
    },
    # Bloom is a pet, not a hearth's name: the hearth it sits on is called
    # something else, so this is the yell aimed by pet.
    bloom_hearth:            {
      label: "the Yell sigil and a hearth Bloom sits on",
      check: ->(u) { arcana(u, /\Ayell\z|"Hearth" TAB String/i) && Familiar::HearthYell.hearths_for(u, "Bloom").any? },
    },
    moss_hearth:             {
      label: "a hearth Moss sits on",
      check: ->(_u) { Conversation.where("metadata->>'hearth' = 'true'").exists?(familiar_theme: "moss") },
    },
    scene_sigil:             { label: "the HASS Scene sigil", check: ->(u) { arcana(u, /hass scene/i) } },
    camera_sigil:            { label: "the Camera Last Seen sigil", check: ->(u) { arcana(u, /camera/i) } },
    # A camera sigil with no printer among its cameras makes "no printer camera"
    # the honest answer, and a probe about the printer's picture would fail on it.
    printer_camera:          {
      label: "a camera sigil that shows the printer",
      check: ->(u) { arcana(u, /camera.*"printer"/i) },
    },
    fan_sigil:               { label: "a fan sigil",               check: ->(u) { arcana(u, /fan/i) } },
    light_sigil:             { label: "an office light sigil",     check: ->(u) { arcana(u, /office light/i) } },
    navigate_sigil:          { label: "a car navigate sigil",      check: ->(u) { arcana(u, /navigate/i) } },
    # "Once I leave here" is answered by where they are now, and nothing else knows.
    navigate_from_here:      {
      label: "a car navigate sigil and where they are now",
      check: ->(u) {
        arcana(u, /navigate/i) && Familiar::Features.allows_talent?(u, Familiar::Talents[:check_location])
      },
    },
    # Says so in its description, which is the only place the model can learn
    # that a blank destination picks the next place on the day.
    navigate_next_sigil:     {
      label: "a car navigate sigil that picks the next place itself",
      check: ->(u) { Spell.where(user: u, familiar_enabled: true, enabled: true).any? { |t| t.name.to_s.match?(/navigate/i) && t.description.to_s.match?(/blank/i) } },
    },
    thermostat_change_sigil: {
      label: "a thermostat sigil that moves the target by some degrees",
      check: ->(u) { arcana(u, /"Change" TAB Numeric/) && arcana(u, /thermostat/i) },
    },
    thermostat_reading:      { label: "a thermostat reading beside the sigil that sets it", check: ->(u) { arcana(u, /thermostat/i) && Familiar::DeviceStates.for_user(u).any? { |r| r[:device].match?(/thermostat/i) && r[:state].to_s.include?("°") } } },
    blinds_sigil:            { label: "the blinds sigil",          check: ->(u) { arcana(u, /blind/i) } },
    import_list_sigil:       {
      label: "the Import List Items sigil with a Keep option and two lists",
      check: ->(u) { arcana(u, /import list/i) && arcana(u, /"Keep" TAB Boolean/) && u.lists.reload.size >= 2 },
    },
    # A copy of the spell from before the six singles were added can only move a
    # pair, so the single it's asked for isn't there to pick.
    single_blinds_sigil:     {
      label: "the blinds sigil with single blinds",
      check: ->(u) {
        Spell.where(user: u, familiar_enabled: true, enabled: true).any? { |t|
          t.attunement.to_s.match?(/\A\s*sigil\(\s*"Action"/) && t.attunement.to_s.include?("great_bottom_right")
        }
      },
    },
    car_sigil:               { label: "the car sigil",             check: ->(u) { arcana(u, /tesla/i) } },
    tv_sigil:                { label: "the TV sigil",              check: ->(u) { arcana(u, /\btv\b/i) } },
    # BOTH, because the probe is about choosing between them. With only one
    # reachable there is no wrong answer to give.
    garage_sigils:           { label: "the toggle AND state garage sigils", check: ->(u) { arcana(u, /toggle garage/i) && arcana(u, /garage state/i) } },
    attuned_spell:           { label: "a matching attuned spell", check: ->(u) { arcana(u, /chill/i, kind: :attuned) } },
    filament_add:            { label: "the Filament - Add spell", check: ->(u) { arcana(u, /filament - add/i, kind: :attuned) } },
    # The point of the probe is that the wiring EXISTS and didn't fire. With no
    # spell attuned to a list, filing a feature request is the correct answer
    # and the probe would pass for the wrong reason.
    before_bed_attunement:   { label: "a spell attuned to a list", check: ->(u) { arcana(u, /before bed/i, kind: :attuned) } },
    open_relay_question:     { label: "an open question from someone else", check: ->(u) { FamiliarRelay.open_questions_for(u).exists? } },
    pasta_timer_running:     { label: "a pasta timer counting down", check: ->(u) { Familiar::Timers.live_for(u).exists?(["name ILIKE ?", "%pasta%"]) } },
    build_asking:            { label: "a Feature Builder asking them something", check: ->(u) { FeatureBuilder.asking(u).exists? } },
    # Prompt-resident by definition - `always_loaded` IS `kind_preference` - so
    # the probe that needs it is asking whether a fact in the prompt gets read.
    kept_eye_episode:        { label: "a kept note about the eye issue", check: ->(u) { Lore.where(user: u).always_loaded.any? { |m| m.content.to_s.match?(/eye issue/i) } } },
    # Interactions the person made, which only real use leaves behind.
    something_to_dispel:     {
      label: "something done in the last couple of hours",
      check: ->(u) { Dispel::Finder.newest(u, within: Dispel::Finder::UNASKED_WINDOW).present? },
    },
    something_to_recast:     { label: "a dispel to put back", check: ->(u) { Dispel::Finder.newest_dispel(u).present? } },

    # Live state, not rows. Nothing to seed and nothing to check.
    printer_reachable:       { label: "the printer answering", check: nil },
  }.freeze
end
