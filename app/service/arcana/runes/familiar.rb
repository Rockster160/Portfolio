class Arcana::Runes::Familiar < Arcana::Runes::Base
  def transmute(value)
    @casting.transmute(value, :String)
  end

  # Methods whose last argument is a block of named settings - `who`, `face` -
  # one line each, written as `Keyword.who("me")` and shown as just "who".
  NAMED_SETTINGS = %i[omen hearthOmen dream mood yell timer message button miniOmen notice].freeze
  # Settings a block may give more than once, each line adding to the list.
  LISTED_SETTINGS = %i[who groups].freeze
  # Calls a block may hold besides its named lines, each collected under its
  # plural - `Familiar.button(...)` lines inside a `Familiar.message` block.
  NESTED_CALLS = { button: :buttons }.freeze

  def execute(line)
    return fallback(line) unless NAMED_SETTINGS.include?(line.methodname.to_sym)

    args = Array.wrap(line.args)
    block = args.last.is_a?(::Array) ? args.pop : nil
    send(line.methodname, *evalargs(args), named_settings(block))
  end

  # [Familiar]
  #   #say(Text)::Boolean
  #   #notice("Message" Text BR content([who:[%WHO%] icon:String color:String push:Boolean]))::Boolean
  #   #sayEvent("Event" Numeric|Hash|AgendaItem BR "Message" String)::Numeric
  #   #prompt(Text)::Boolean
  #   #command("Key" String)::Boolean
  #   #photo("Image" String BR "Caption" String)::Boolean
  #   #checklist("List" String BR "Message" Text)::Numeric
  #   #label(["box" "game" "spell" "link" "address"] BR "Name" String BR "Title" String? BR "Who" String?)::Boolean
  #   #omen("Key" String BR "Message" Text BR "Who" String BR "Groups" String BR "Icon" String)::Boolean
  #   #resolve("Key" String BR "Message" Text BR "Who" String)::Boolean
  #   #message("Key" String BR "Message" Text BR content([who:[%WHO%] Familiar.button]))::Numeric
  #   #button("Label" String BR content([invoke:String data:Hash resolve:Boolean resolved:String color:String]))::Hash
  #   #resolveMessage("Key" String BR "Message" Text BR "Who" String)::Boolean
  #   #miniOmen("Key" String BR "Label" String BR "Detail" String BR "Who" String BR content([color:String pinned:Boolean invoke:String data:Hash tap:String tapData:Hash]))::Boolean
  #   #clearMiniOmen("Key" String BR "Who" String)::Boolean
  #   #rotate("Key" String BR "Label" String BR Numeric ["seconds" "minutes" "hours"] BR "Again" String BR "Done adds" String " to " String)::Boolean

  # Byte/Moss says the text verbatim — a fixed inbound message dropped into the
  # user's Familiar conversation, plus a push. Use when the wording is yours and
  # should land exactly as written.
  def say(message)
    text = message.to_s.strip
    return false if text.empty?

    deliver(text)
    true
  end

  # A banner in the thread instead of a message: the centered pill a talent
  # receipt uses, for news that only needs noting - the car arriving, a print
  # starting. It isn't unread and doesn't buzz the phone unless `push` is on.
  #
  # The block is optional: `who` as for `omen`, `icon` for the glyph at its
  # front (a message opening with one gives it up), `color` (green, blue,
  # purple, amber, red, or a hex) and `push`.
  #
  # Returns false when it reached nobody.
  def notice(message, options=nil)
    opts = options.to_h
    posted = recipients_for(Array(opts[:who]).join(",")).count { |user|
      ::Familiar::Notice.post!(
        user:     user,
        body:     message,
        icon:     opts[:icon],
        color:    opts[:color],
        push:     opts[:push] == true || opts[:push].to_s == "true",
        metadata: { source: :arcana },
      ).present?
    }
    posted.positive?
  end

  # The same fixed message, but delivered to whoever the EVENT belongs to
  # rather than to whoever's spell is running. Returns how many people it
  # reached, so a spell can tell "nobody uses Familiar" from "sent".
  #
  # The travel alerts are the reason this exists. They are computed by the
  # spell OWNER's spells — the car and the address book are theirs — but the
  # event may be on somebody else's calendar, and "leave by 5:30" is no use to
  # the person not going. `Agenda#subject_users` is the whose-day-is-it rule; a personal
  # calendar answers with its owner however widely it's shared, a joint one
  # answers with everybody. Someone from the household who said they're going
  # hears it too, whoever's calendar it's on.
  #
  # Nobody gets a companion spun up for them by a notification: the audience
  # is narrowed to people who already have a Familiar conversation. An event
  # that can't be resolved reaches nobody and says so with a 0 — better a
  # missing message than one sent to a guess.
  def sayEvent(event, message)
    text = message.to_s.strip
    item = resolve_item(event)
    return 0 if text.empty? || item.blank?

    users = audience(item).to_a
    users.each { |user| deliver_to(user, text) }
    users.size
  end

  # Byte/Moss puts a picture in front of them — a camera frame, above all.
  #
  # `image` is base64, which is how HASS's `camera_frame` script hands a frame
  # back (`image_b64`). Arcana can't carry bytes and doesn't need to: the string
  # comes out of one HTTP response and goes straight into a blob.
  #
  # `caption` is optional — an image on its own is a real message here, same as
  # it is from the composer. The push still needs words, so a captionless one
  # says something anyway rather than buzzing a blank notification.
  #
  # Returns false rather than raising when the image doesn't decode, so a spell
  # can say "I couldn't get a frame" instead of dying halfway through.
  def photo(image, caption=nil)
    images = ::ImageIntake.from_base64(image, filename: "camera.jpg")
    return false unless images.ok?

    text = caption.to_s.strip
    deliver(text, files: images.blobs, push_title: text.presence || "📷 New photo")
    true
  end

  # The named list, put in front of them as a row of empty checkboxes - one per
  # item - under `message`. Ticking one takes that item off the list, the same
  # act as checking it off in the app; unticking puts it back.
  #
  # Returns how many boxes went up, so a spell can tell "there was nothing left
  # to do" from "sent". An empty list posts NOTHING and answers 0: a bedtime
  # nudge listing no items is a buzz about nothing, and the caller is better
  # placed to decide whether that deserves words of its own.
  def checklist(list_name, message)
    list = ::List.by_name_for_user(list_name.to_s, @casting.user)
    text = message.to_s.strip
    return 0 if list.nil? || text.empty?

    ::Familiar::ListChecklist.post!(user: recipient, list: list, text: text)
  end

  # A QR label put in front of them as the same card asking the familiar for
  # one gives: the label as it prints, with Print for the label printer beside
  # them. Nothing prints from here. `kind` and `name` pick it the way the
  # familiar does (a box by handle or name, a game, a spell, a link, an
  # address), `title` replaces the words above the code, and `who` is whose
  # thread it goes to, as for `omen`. False when `who` names nobody.
  def label(kind, name, title=nil, who=nil)
    found = ::LabelPrinter::Labels.resolve!(@casting.user, kind: kind, name: name.to_s.presence, title: title.presence)
    people = recipients_for(who)
    people.each { |person|
      ::LabelPrinter::Card.post!(user: person, conversation: ::Familiar::CompanionRelay.conversation_for(person), label: found)
    }
    people.any?
  end

  # Something that needs DOING, held open until it's dealt with.
  #
  # Everything else here is news - it happened, it's said, it's over. A
  # condition isn't like that: "the laundry gate is open" goes on being true
  # until somebody closes the gate, and saying it again an hour later doesn't
  # help. This posts one message and keeps it: calling it again on the same key
  # rewrites that same message rather than adding another notification for
  # something already on screen, and counts the occurrence on it.
  #
  # `key` is the identity of the condition and is entirely yours. It is the only
  # coupling between the thing that NOTICES and the thing that CLEARS, which are
  # rarely the same sensor or even the same day.
  #
  # Returns false when it reached nobody - no key, no words, no companion thread
  # yet, or a name nobody in the house goes by - so a spell can tell that from a
  # message that landed.
  #
  # Everything else is optional, one named line each in its block (see
  # `omen_options`).
  def omen(key, message, options=nil)
    opts = omen_options(options)
    delivered = recipients_for(opts[:who]).count { |user|
      ::Familiar::Omens.raise!(user: user, key: key, body: message, **opts.except(:who)).present?
    }
    delivered.positive?
  end

  # The same condition as `omen`, shown ONLY on the hearths its groups aim it at:
  # the pet's bubble and the face it holds, with no message in the thread, no
  # push and nothing in the chat strip. Re-asserting it while it stands changes
  # nothing, so a spell can call it on every pass. Cleared with `resolve`. Use a
  # key of its own - one an `omen` also uses stays that omen.
  def hearthOmen(key, message, options=nil)
    return false if message.to_s.strip.empty?

    opts = omen_options(options)
    held = recipients_for(opts[:who]).count { |user|
      ::Familiar::Omens.hold!(user: user, key: key, body: message, **opts.except(:who)).present?
    }
    held.positive?
  end

  # A want or an idea, shown in the thought bubble of the hearths its groups aim
  # it at - Whisper wanting food, something worth doing today. Hearth-only like
  # `hearthOmen`: nothing in the thread, no push. The newest one sent is the one
  # a hearth shows, and the pet wears its face (thinking when blank) only while
  # nothing stronger wants the pet. Cleared with `resolve`.
  def dream(key, message, options=nil)
    return false if message.to_s.strip.empty?

    opts = omen_options(options)
    held = recipients_for(opts[:who]).count { |user|
      ::Familiar::Omens.hold!(user: user, key: key, body: message, dream: true, **opts.except(:who)).present?
    }
    held.positive?
  end

  # A look and nothing else: the hearths its groups aim it at have their pet wear
  # it while it stands, with no bubble, no message and no push. The look is a
  # `face` by name, or a mood on the faces' axes - `warmth`, `play`, `weight`,
  # `strain`, each 0 to 1, only the ones given counting - which every pet
  # answers with its own face. `reach` is how far from that point a face may be
  # and still be picked; blank leaves it to each face's own. Re-asserting it
  # while it stands changes nothing. Cleared with `resolve`.
  def mood(key, options=nil)
    opts = omen_options(options)
    return false if opts[:mood].nil? && opts[:expression].blank?

    held = recipients_for(opts[:who]).count { |user|
      ::Familiar::Omens.hold!(user: user, key: key, body: nil, **opts.except(:who, :icon)).present?
    }
    held.positive?
  end

  # The pet on the hearth named `hearth` yells `message`: the thought bubble and
  # the playful/surprised shouting a very high list item gets, with no list
  # behind it. A leading emoji (or `icon`) shows big. `hearth` is a hearth's name
  # or its pet's name, or "all" for every hearth this spell's owner can open - a
  # blank or unknown name yells nowhere, returns false, and lists the hearths it
  # knows in the output. `sound` plays once as it starts, or over and over until
  # it stops with `repeat`; `minutes` stops it on its own.
  # It also stops on `resolve` with the same key, or a tap on the pet.
  def yell(key, message, options=nil)
    opts = options.to_h
    hearths = ::Familiar::HearthYell.yell!(
      user:    @casting.user,
      hearth:  opts[:hearth],
      key:     key,
      body:    message,
      icon:    opts[:icon],
      sound:   opts[:sound],
      minutes: opts[:minutes],
      repeat:  opts[:repeat].present?,
    )
    if hearths.empty? && ::Familiar::HearthYell.hearths_for(@casting.user, opts[:hearth]).empty?
      names = ::Familiar::HearthYell.hearth_labels(@casting.user).join(", ").presence || "none"
      said = opts[:hearth].to_s.strip
      missing = said.empty? ? "No hearth named to yell on" : "No hearth called \"#{said}\""
      @casting.ctx[:output] << "#{missing} - hearths: #{names}"
    end
    hearths.any?
  end

  # Plays `sound` on the hearth named `hearth` (by its own or its pet's name, or
  # "all"), and nowhere else. A name no hearth has plays nothing, returns false,
  # and lists the hearths it knows in the output, as `yell` does.
  def sound(hearth, sound)
    played = ::Familiar::HearthSound.play!(user: @casting.user, hearth: hearth, sound: sound)
    if ::Familiar::HearthYell.hearths_for(@casting.user, hearth).empty?
      names = ::Familiar::HearthYell.hearth_labels(@casting.user).join(", ").presence || "none"
      @casting.ctx[:output] << "No hearth called \"#{hearth.to_s.strip}\" - hearths: #{names}"
    end
    played.any?
  end

  # A message with buttons under it - a question for the people it concerns,
  # each in their own thread, answered by a press. Not an omen: nothing pins
  # and nothing stands open, so leaving it unanswered is fine.
  #
  # The block takes `who` lines like `omen`, and `Familiar.button(...)` lines,
  # one per button. `key` ties the copies together: one press can settle all
  # of them, and so can `resolveMessage` from another spell. Sending again under
  # a key still waiting replaces the older one. Blank makes one up.
  #
  # Returns how many people it reached.
  def message(key, text, options=nil)
    opts = options.to_h
    ::Familiar::MessageButtons.send!(
      owner: @casting.user, users: recipients_for(Array(opts[:who]).join(",")),
      key: key, text: text, buttons: opts[:buttons],
    )
  end

  # One button for `message`. Pressing it invokes the scope in `invoke` with `data` (a Hash),
  # as this spell's owner, with `pressed_by` added - so what it does is whatever
  # is attuned there, built like any other automation. `resolve` (on unless set
  # false) settles every copy on the press; `resolved` is what they then say
  # instead of "<who> pressed ..."; `color` is `primary`, `danger` or a hex.
  def button(label, options=nil)
    options.to_h.merge(label: label.to_s)
  end

  # Settles a `message` from elsewhere - the thing it asked about happened by
  # itself. Its buttons go, and `message` (if any) shows where they were.
  # Returns false when nothing was waiting under that key.
  def resolveMessage(key, message, who=nil)
    ::Familiar::MessageButtons.settle!(owner: @casting.user, users: recipients_for(who), key: key, text: message).positive?
  end

  # It's been dealt with. The message `omen` left in the thread is rewritten
  # where it stands, so the thing that was outstanding now reads as handled -
  # no second message, and nothing left saying a condition that has passed.
  #
  # `message` is what it should say now; leave it blank and it keeps its own
  # words and simply stops reading as outstanding.
  #
  # `who` has to match whoever the omen was raised for, and the easy way to get
  # that right is to pass the same thing both times.
  #
  # A `yell` under the key stops too, on every hearth this spell's owner can open.
  #
  # Returns false when nothing was open under that key for anybody, which is how
  # a check that runs on a schedule tells "I just cleared something" from "it was
  # already fine" without keeping track itself.
  def resolve(key, message, who=nil)
    cleared = recipients_for(who).count { |user|
      ::Familiar::Omens.resolve!(user: user, key: key, body: message).present?
    }
    yells = ::Familiar::HearthYell.resolve!(user: @casting.user, key: key)
    cleared.positive? || yells.any?
  end

  # The hero's other notice: a chip pinned top-right, not the omen bar along
  # the bottom. Where `omen` is a standing CONDITION held open in the thread,
  # this is a small persistent marker on the hero itself - "the gate is open and
  # the dog is loose" sitting in the corner while it's true, gone the moment it
  # isn't.
  #
  # `key` is the chip's identity, the only coupling between what sets it and what
  # clears it. It travels in a URL path, so it must be lowercase with no dots or
  # slashes (colons are fine) - see `BackgroundProcess::KEY_RX`.
  #
  # `label` is the whole chip and gets about 20 characters; `detail` is its hover
  # title and can say more. `who` works exactly like `omen`'s - blank is the
  # spell owner, a name reaches that person's hero, "house" reaches everyone -
  # but each hero is a window onto its own owner's machinery, so a shared
  # condition is usually set for one person.
  #
  # Raised as `waiting`: the stale and age-out sweeps leave `waiting`/`failed`
  # chips alone (`BackgroundProcess::PARKED`), which is what a standing condition
  # wants - it stays until something clears it rather than quietly ageing off the
  # strip while it's still true.
  #
  # The optional block is for a chip that stands for a state somebody is IN:
  # `color` (green, blue, purple, amber, red, or a hex), `pinned` to put it
  # ahead of every other chip, and the scope in `invoke` + `data` for a tap on its
  # × - so clearing it by hand is also how they end what it stands for.
  # `tap` + `tapData` invoke on a tap of the chip itself. `clearMiniOmen`
  # invokes nothing.
  #
  # `expect` is for work that ends on its own, like a deploy: about how many
  # seconds it takes. The chip runs rather than waits, and a bar along its
  # bottom fills over `expect`, or over the slowest of the same key's last few
  # runs when one took longer.
  #
  # Returns false when it reached nobody with a Familiar hero to show it.
  def miniOmen(key, label, detail=nil, who=nil, options=nil)
    # The block lands in whichever slot follows the last argument given.
    options, who = who, nil if who.is_a?(::Hash)
    options, detail = detail, nil if detail.is_a?(::Hash)
    opts = options.to_h
    look = {
      color:    opts[:color],
      pinned:   opts[:pinned],
      invoke:   opts[:invoke],
      data:     opts[:data],
      tap:      opts[:tap],
      tap_data: opts[:tapData],
      owner_id: @casting.user.id,
      expect:   opts[:expect],
    }.compact
    state = look[:expect].to_i.positive? ? :running : :waiting
    posted = recipients_for(who).count { |user|
      ::BackgroundProcess.note(
        user: user, key: key.to_s, name: label.to_s,
        detail: detail.presence, state: state, source: :arcana, metadata: look
      ).present?
    }
    posted.positive?
  end

  # The condition passed - take the chip off the hero. Idempotent, and the same
  # key/who the chip went up with. Returns false when there was nothing open
  # under that key, the way `resolve` does, so a scheduled re-check can tell "I
  # just cleared one" from "already fine".
  def clearMiniOmen(key, who=nil)
    cleared = recipients_for(who).count { |user|
      ::BackgroundProcess.clear(user: user, key: key.to_s).present?
    }
    cleared.positive?
  end

  # The words that mean the whole house rather than one person, and the ones that
  # mean whoever the spell already belongs to. Spelled out rather than
  # pattern-matched because these are typed into a spell once, and a near miss
  # has to fail loudly instead of quietly meaning something else.
  HOUSEHOLD = %w[house household home everyone everybody all].freeze
  ME        = %w[me myself i owner].freeze

  # Same unit set the schema offers. Anything else is a typo rather than a
  # duration, and a rotation silently landing in seconds when "minutes" was
  # meant is 75 seconds of laundry.
  ROTATE_UNITS = { "seconds" => 1, "minutes" => 60, "hours" => 3600 }.freeze

  # A visible countdown that comes back and ASKS whether to go round again —
  # the laundry, above all. `key` is the loop's identity: calling this again
  # while one is live restarts it and answers any question already on screen,
  # which is what makes a physical button press mean "I rotated it".
  #
  # `item`/`list` are the follow-up left behind when they answer Done ("Fold
  # Laundry" onto TODO); leave either blank and Done just ends the loop.
  # Returns false when there's nowhere to put the countdown — nobody's Familiar
  # thread exists yet — so a spell can tell that from a timer that ran.
  def rotate(key, label, number, interval, again, item, list)
    seconds = duration_seconds(number, interval)
    return false if key.to_s.strip.empty? || seconds < 1

    ::Familiar::RotationTimer.start!(
      user:      recipient,
      key:       key.to_s.strip,
      label:     label.to_s.strip,
      seconds:   seconds,
      again:     again.to_s.strip.presence,
      follow_up: { item: item.to_s.strip.presence, list: list.to_s.strip.presence },
      place:     ::Familiar::Timers.placement(nil, hearth_id: pressed_hearth_id),
    ).present?
  end

  # A countdown on the hero. Everything but the length is optional, one named
  # line each in its block: `label`, `hearth` (a hearth this account can reach, a
  # household member's shared hearth included) and `groups` (every hearth watching
  # one of them). A spell run from a hearth's button lands on that hearth when
  # neither is given. Rings like any other Familiar timer. Returns false for a
  # length under a second; raises when the hearth named isn't one it can reach.
  def timer(number, interval, options=nil)
    seconds = duration_seconds(number, interval)
    return false if seconds < 1

    opts = options.to_h
    hearth = opts[:hearth].to_s.strip
    named = (::Familiar::Timers.find_hearth!(recipient, hearth).id if hearth.present?)
    ::Familiar::HearthFeedGroups.remember!(recipient, opts[:groups])
    ::Familiar::Timers.create!(
      user:    recipient,
      seconds: seconds,
      label:   opts[:label].to_s.strip.presence,
      place:   ::Familiar::Timers.placement(nil, hearth_id: named || pressed_hearth_id, groups: Array(opts[:groups]).join(",")),
    ).present?
  end

  # Re-dispatches a fresh in-character familiar turn seeded by the text, so the
  # reply reads like Byte/Moss talking rather than a canned string. `familiar_invocation`
  # is what marks the resulting reply self-initiated (see Familiar::Oracle::Turn), so it
  # pushes even when the app is foregrounded.
  def prompt(seed)
    text = seed.to_s.strip
    return false if text.empty?

    user = recipient
    ::Familiar::CompanionDelivery.deliver_prompt(
      user:         user,
      conversation: ::Familiar::CompanionRelay.conversation_for(user),
      seed:         text,
      metadata:     { kind: :familiar_invocation, hidden: true, source: :arcana },
    )
    true
  end

  # Runs whatever was attached to this key by telling Familiar "set <key> to ...":
  # saved talent calls run straight away, saved words go back to Familiar as a fresh
  # request. The key is the spell owner's, since the spell is theirs. False when
  # nothing is attached.
  def command(key)
    ::Familiar::Commands.run!(@casting.user, key.to_s, press: pressed_type)
  end

  private

  # The settings block, one named line each:
  #
  # `who` is who it is FOR, one line per person: "me" (whoever's spell this
  # is, and the default), "everyone" in the household, or a member by name.
  # The editor offers exactly those (Arcana::Schema fills them in). See
  # `recipients_for`.
  # `groups` aims it at a hearth: a hearth shows it only when these overlap the
  # groups it watches, the same "any of these" match chores use. Blank means it
  # belongs to no hearth and stands in the chat strip alone. One line per group,
  # or a comma string ("Whisper, Puppy").
  # `icon` is an optional glyph (an emoji like "🍖") the HEARTH shows in place of
  # the sentence, read from across the room where words can't be; the chat strip
  # keeps the words.
  # `face` is a face the hearth's pet holds while it stands - the laundry gate's
  # pounce - by name, typed freely. A system face (sleeping, thinking, wave)
  # every pet wears; any other only a pet with that drawing, and one without
  # keeps to its own feelings. A name no pet has is noted in the spell's output
  # and changes nothing.
  # `warmth`, `play`, `weight`, `strain` (and `reach`) are the look as a mood -
  # see `mood` - which each pet answers with its own face; with a `face` too,
  # it's what a pet without that face wears.
  # Neither keeps the generic alarm shuffle (a dream thinks).
  # `strength` is how strongly that face wants the pet, on Familiar::FaceStrength's
  # 1-100 scale: the strongest face standing shows. Blank keeps the usual - an
  # omen's sits over a mood, a dream's only over an idle one.
  def omen_options(options)
    opts = options.to_h
    face = opts[:face].to_s.strip.presence
    if face && !::Familiar::Faces.known?(face)
      @casting.ctx[:output] << "No pet has a face called \"#{face}\" - they keep to their own feelings"
    end

    {
      who:        Array(opts[:who]).join(","),
      groups:     Array(opts[:groups]).flat_map { |g| g.to_s.split(",") }.map(&:strip).compact_blank,
      icon:       opts[:icon],
      expression: face,
      strength:   opts[:strength],
      mood:       ::Familiar::Moods.reading(opts.slice(*::Familiar::Moods::SETTINGS)),
    }
  end

  # `{ who: ["me", "Chelsea"], face: "eager" }` from the block's named lines.
  # Anything that isn't a named line is ignored rather than guessed at.
  def named_settings(block)
    Array.wrap(block).flatten.each_with_object({}) { |parser, settings|
      next unless parser.is_a?(::Arcana::Parser)
      next if parser.commented? || parser.inline_comment?

      nested = NESTED_CALLS[parser.methodname.to_s.to_sym] if parser.objname == :Familiar
      next settings[nested] = [*settings[nested], @casting.execute_block(parser)] if nested
      next unless parser.objname == :Keyword

      name = parser.methodname.to_s
      next unless name.match?(/\A[a-z_]/)

      value = @casting.execute_block(parser)
      key = name.to_sym
      settings[key] = LISTED_SETTINGS.include?(key) ? [*settings[key], value] : value
    }
  end

  def duration_seconds(number, interval)
    unit = ROTATE_UNITS[interval.to_s.downcase.sub(/s?\z/, "s")]
    return 0 if unit.nil?

    @casting.transmute(number, :Numeric).to_i * unit
  end

  def deliver(text, files: [], push_title: nil)
    deliver_to(recipient, text, files: files, push_title: push_title)
  end

  def deliver_to(user, text, files: [], push_title: nil)
    ::Familiar::CompanionDelivery.deliver_plain(
      user:         user,
      conversation: ::Familiar::CompanionRelay.conversation_for(user),
      text:         text,
      files:        files,
      metadata:     { kind: :familiar, source: :arcana },
      push_title:   push_title || text,
    )
  end

  # An id, the serialized hash an agenda invocation carries, or the record
  # itself — the three shapes a spell can be holding. Scoped to the
  # executing user, so a spell can only speak about events it can already see.
  def resolve_item(value)
    return value if value.is_a?(::AgendaItem)

    id = (value.is_a?(::Hash) ? (value[:id] || value["id"]) : value)
    return nil if id.blank?

    ::AgendaItem.locate_for_user(id, @casting.user)
  end

  # Who an omen is for: a comma-separated list of first names, "me", or a word
  # meaning the whole house. Blank is the spell's own recipient.
  #
  # A list rather than one name because the common case for a household
  # condition is not "everybody" - it is the two people it concerns. An open
  # gate is open for whoever walks past it and the person who can shut it is
  # whoever happens to be home, but a housemate who has nothing to do with the
  # dog does not need a warning about the dog. "me, chelsea" says that; "house"
  # would say something bigger and slightly wrong, and the way that goes wrong
  # is an omen somebody learns to swipe away.
  #
  # Each person gets their own bubble in their own thread under the same key -
  # the one-open-per-key index is per user - so one `resolve` under that key
  # clears every one of them and nobody is left looking at a warning about
  # something already dealt with.
  #
  # A name that matches nobody reaches NOBODY, and the false that comes back is
  # the whole report. Falling back to the owner would put somebody else's omen
  # on their phone and look like it had worked.
  #
  # Same gate as `audience`: only people who already have a Familiar thread.
  # Nobody gets a companion spun up for them by a notification.
  def recipients_for(who)
    names = who.to_s.downcase.split(",").map(&:strip).compact_blank
    return [recipient] if names.empty?

    house = @casting.user.chore_household
    names.flat_map { |name|
      if ME.include?(name)
        [recipient]
      elsif HOUSEHOLD.include?(name)
        house ? with_companions(house.members) : [recipient]
      else
        Array(house&.member_named(name))
      end
    }.uniq
  end

  def with_companions(users)
    ids = ::Conversation.where(mode: :familiar).select(:user_id)
    users.where(id: ids).to_a
  end

  def audience(item)
    people = item.agenda.subject_users.or(::User.where(id: going_guest_ids(item)))
    people.where(id: ::Conversation.where(mode: :familiar).select(:user_id))
  end

  # Whoever was asked to it and said they're going, from the calendar owner's
  # household. They leave from the same home, so the owner's leave-by is theirs.
  def going_guest_ids(item)
    household = item.agenda.user&.chore_household_user_ids.to_a
    item.invitations.accepted.where(user_id: household).select(:user_id)
  end

  # The hearth whose button ran this spell, so a timer it starts shows there.
  def pressed_hearth_id
    input = @casting.input_data
    input.is_a?(::Hash) ? input[:hearth_id].presence : nil
  end

  # The kind of press that invoked this spell, when a button did: its invocation
  # data carries `type` ("single", "hold"). Anything else is no press.
  def pressed_type
    input = @casting.input_data
    type = input[:type].to_s if input.is_a?(::Hash)
    type if type&.match?(::Familiar::Commands::PRESS_RX)
  end

  # Who the message is actually FOR, which is not always whose spell this is.
  #
  # A SHARED spell runs as its owner — `@casting.user` is the owner even when
  # somebody else asked, and that is deliberate: running as the owner is how the
  # spell reaches their HASS credentials at all (Spell#execute runs as
  # `spell.user`). Delivering to `@casting.user` would answer the asker's question in
  # the owner's thread and leave hers empty, which is a picture of her front door arriving on somebody
  # else's phone.
  #
  # The cast log already knows who asked. `auth_type: :familiar` carries the
  # acting user's id for exactly this — see the enum note on CastLog.
  #
  # Anything NOT cast through the familiar — a prophecy, an invocation, an `incant:` — has no asker
  # and the owner is the right answer.
  def recipient
    cast_log = @casting.cast_log
    return @casting.user unless cast_log&.auth_type.to_s == "familiar"

    ::User.find_by(id: cast_log.auth_type_id) || @casting.user
  end
end
