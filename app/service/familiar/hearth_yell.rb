module Familiar
  # A yell on a hearth: the pet shouting something in its thought bubble,
  # flipping between playful and surprised, the same as it does for a very high
  # item on the hearth's list - only set straight on a hearth BY NAME, with no
  # list behind it.
  #
  # It lives on the hearth itself (`metadata.yells`, keyed by the caller's key)
  # rather than on anyone's omens, so every screen showing the hearth shows it,
  # whoever is signed in there. It stands until a `resolve!` on its key, its
  # `minutes` running out, or somebody tapping the pet (see Familiar::Pat).
  module HearthYell
    module_function

    KEY = "yells".freeze
    ALL = "all".freeze

    # The hearths `name` points at among the ones `user` may open: the one so
    # named (case aside), else every hearth whose pet has that name, or every
    # one of them for "all". Blank names none.
    def hearths_for(user, name)
      name = name.to_s.strip.downcase
      return [] if name.empty?

      hearths = ::Conversation.accessible_hearths_for(user).to_a
      return hearths if name == ALL

      named = hearths.select { |hearth| hearth.display_name.to_s.strip.downcase == name }
      named.presence || pets_named(hearths, name)
    end

    # The hearths among `hearths` whose pet answers to `name` ("Moss", "Moss's"
    # or "Moss's hearth"), case aside.
    def pets_named(hearths, name)
      name = name.to_s.strip.downcase.sub(/\s+(?:hearth|board)\z/, "").sub(/['\u2019]s\z/, "")
      hearths.select { |hearth| hearth.familiar_name.to_s.downcase == name }
    end

    # The names `user` can aim a yell at.
    def hearth_names(user)
      ::Conversation.accessible_hearths_for(user).map(&:display_name).sort
    end

    # The pets on the hearths `user` can open, for aiming by pet instead.
    def pet_names(user)
      ::Conversation.accessible_hearths_for(user).map(&:familiar_name).uniq.sort
    end

    # Each hearth with its pet, "Kitchen (Moss)", for saying what there is.
    def hearth_labels(user)
      hearths = ::Conversation.accessible_hearths_for(user).to_a
      hearths.map { |hearth| label(hearth) }.sort
    end

    def label(hearth)
      "#{hearth.display_name} (#{hearth.familiar_name})"
    end

    # Yells on every hearth `name` points at. A leading emoji in `body` becomes
    # the icon when no `icon` is given. Saying it again under a standing key
    # replaces its words and starts it over. `repeat` plays `sound` again and
    # again until the yell stops, rather than once as it starts. Returns the
    # hearths it reached.
    def yell!(user:, hearth:, key:, body:, icon: nil, sound: nil, minutes: nil, repeat: false)
      hearths = hearths_for(user, hearth)
      hearths.each do |target|
        yell_on!(target, key: key, body: body, icon: icon, sound: sound, minutes: minutes, repeat: repeat)
      end
      hearths.select { |target| yells(target).key?(key.to_s.strip) }
    end

    # The same as `yell!`, on one hearth already in hand. Returns the hearth, or
    # nil when there was nothing to yell.
    def yell_on!(target, key:, body:, icon: nil, sound: nil, minutes: nil, repeat: false)
      key = key.to_s.strip
      glyph, text = ::Familiar::HearthList.split_glyph(body.to_s.strip)
      return if key.empty? || text.blank?

      notes = ::Familiar::HearthSound.notes(sound).presence
      now = Time.current
      expires_at = now + minutes.to_f.minutes if minutes.to_f.positive?
      entry = {
        "body"       => text,
        "icon"       => icon.to_s.strip.presence || glyph,
        "sound"      => notes,
        "repeat"     => (true if notes && repeat),
        "raised_at"  => now.iso8601(3),
        "expires_at" => expires_at&.iso8601(3),
      }.compact

      write!(target) { |yells| yells.merge(key => entry) }
      FamiliarHearthYellExpireWorker.perform_at(expires_at, target.id, key, entry["raised_at"]) if expires_at
      target
    end

    # Stops the yell under `key` on every hearth `user` may open. Returns the
    # hearths it was standing on.
    def resolve!(user:, key:)
      key = key.to_s.strip
      return [] if key.empty?

      standing = ::Conversation.accessible_hearths_for(user).select { |hearth| yells(hearth).key?(key) }
      standing.each do |hearth|
        clear!(hearth, key)
      end
    end

    # Stops the yell under `key` on this hearth, or every yell on it when `key`
    # is nil. `raised_at` stops it only if it is still that same yell, so a
    # timer set for an earlier telling leaves a newer one standing.
    def clear!(hearth, key=nil, raised_at: nil)
      write!(hearth) { |yells|
        next {} if key.nil?
        next yells if raised_at && yells.dig(key, "raised_at") != raised_at

        yells.except(key)
      }
    end

    # The standing yells, keyed, with any whose time has run out left off.
    def yells(hearth)
      now = Time.current
      hearth.metadata.to_h[KEY].to_h.reject { |_key, yell|
        expires = yell["expires_at"].presence && Time.zone.parse(yell["expires_at"])
        expires && expires <= now
      }
    end

    # Newest first, as the hearth draws them.
    def wire(hearth)
      yells(hearth).map { |key, yell| yell.merge("key" => key) }.sort_by { |yell| yell["raised_at"].to_s }.reverse
    end

    # Rewrites the hearth's yells under a row lock and tells its screens, only
    # when something changed.
    def write!(hearth)
      changed = false
      hearth.with_lock do
        after = yield(yells(hearth))
        next if after == hearth.metadata.to_h[KEY].to_h

        meta = hearth.metadata.to_h
        meta = after.empty? ? meta.except(KEY) : meta.merge(KEY => after)
        hearth.update!(metadata: meta)
        changed = true
      end
      broadcast!(hearth) if changed
      hearth
    end

    # Everyone who can see the hearth: a shared hearth's whole household, else
    # its owner.
    def viewer_ids(hearth)
      owner = hearth.user
      hearth.shared? ? owner.chore_household_user_ids : [owner.id]
    end

    def broadcast!(hearth)
      data = { kind: :hearth_yells, conversation_id: hearth.id, yells: wire(hearth) }
      ::User.where(id: viewer_ids(hearth)).find_each do |viewer|
        ::MonitorChannel.broadcast_to(viewer, { id: :familiar, channel: :familiar, data: data })
      end
    end
  end
end
