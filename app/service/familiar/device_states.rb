module Familiar
  # What the house is doing right now, off the Home Assistant state cache.
  #
  # The cache is `Crystal` key `hass` on the owner, written by the HASS
  # automations as states change — device name to `{state, at, battery}`:
  #
  #     { "Doggy Sensor" => { "state" => "close", "at" => 1786032406, "battery" => 100 } }
  #
  # It's read for anyone in the owner's household, not just the owner, because
  # it describes the house they all live in. Whether the doggy door is shut is
  # not his private information.
  #
  # This closes a gap that produced confident wrong answers. Asked "is the
  # laundry gate open?", the companion's only route was `sigils` — a live
  # call that changes nothing but costs a round trip and needs the right
  # sigil to exist and be described as a READ. When one didn't, the answer
  # was "I can't check that from here", which was false: the state was sitting
  # in a cache the whole time.
  #
  # Cached state is not live state, so every reading carries how old it is. A
  # sensor that last spoke four hours ago is a different answer from one that
  # spoke a minute ago, and collapsing the two is how "the door is closed"
  # becomes a lie.
  module DeviceStates
    module_function

    KEY = :hass
    # The thermostats keep their own crystal, keyed by zone, because two HASS
    # streams fill it. The `hass` rows for the same units only say which
    # stream spoke last ("temperature"), so these replace them.
    THERMOSTAT_KEY = :thermostat
    # The garage door keeps its own crystal too, written by the opener's spells:
    # `was` is the last settled position, `timestamp` when it got there.
    GARAGE_KEY = :garage
    # The 3D printer's spells keep its temperatures under `temps` in their own
    # crystal. The `hass` row the same feed writes (`octoprint`) only names
    # which reading arrived last, so the printer row replaces it.
    PRINTER_KEY = :printer
    PRINTER_FEEDS = %w[octoprint].freeze

    # Past this, a reading is history rather than a state. Still reported — the
    # last thing a sensor said is usually the answer — but the phrasing has to
    # stop implying "right now", which is what STALE_AFTER drives in the prompt.
    STALE_AFTER = 2.hours

    # A weather sensor keeps each reading under what it measures, and its
    # `state` only names which of them arrived last, so that is never shown.
    MEASURES = %w[temperature humidity pressure].freeze

    def available?(user)
      owner = ::User.me
      return false if owner.nil? || user.nil?
      return true if user.id == owner.id

      owner.chore_household_id.present? && user.chore_household_id == owner.chore_household_id
    end

    def raw(user, key=KEY)
      return {} unless available?(user)

      cached = ::User.me.crystals.get(key)
      cached.is_a?(Hash) ? cached : {}
    rescue StandardError => e
      Rails.logger.warn("[Familiar::DeviceStates] #{e.class}: #{e.message}")
      {}
    end

    # Newest first: the thing that just changed is nearly always the thing being
    # asked about.
    #
    # Keys are read indifferently on purpose. Crystal round-trips everything
    # through its serializer and hands back SYMBOLS, while the HASS automations
    # write strings — so reading `info["state"]` works right up until the value
    # has been through the cache once, which is always.
    def for_user(user, now: Time.current)
      thermostats = thermostat_rows(user, now)
      printer = printer_rows(user, now)
      replaced = thermostats.map { |row| row[:device].downcase }
      replaced += PRINTER_FEEDS if printer.any?
      sensors = raw(user).filter_map { |device, info|
        next unless info.is_a?(Hash)
        next if replaced.include?(device.to_s.downcase)

        row = info.with_indifferent_access
        at  = seen_at(row)
        {
          device:   device.to_s,
          state:    sensor_state(row),
          humidity: ("#{row[:humidity]}%" if row[:humidity].present?),
          ago:      (ago_phrase(at, now) if at),
          stale:    (at.nil? || at < now - STALE_AFTER),
          battery:  row[:battery],
        }.compact
      }
      rows = sensors + thermostats + printer + garage_rows(user, now)
      rows.sort_by { |row| [row[:stale] ? 1 : 0, row[:device]] }
    end

    def garage_rows(user, now)
      row = raw(user, GARAGE_KEY).with_indifferent_access
      return [] if row[:was].blank?

      at = Time.zone.parse(row[:timestamp].to_s) if row[:timestamp].present?
      [{
        device: "Garage Door",
        state:  row[:was].to_s.include?("close") ? "closed" : "open",
        ago:    (ago_phrase(at, now) if at),
        stale:  (at.nil? || at < now - STALE_AFTER),
      }.compact]
    rescue ArgumentError
      []
    end

    # The nozzle and bed as they are, with what each is heating to. A target
    # of 0 means that heater is off, so it's left out rather than read as 0°.
    def printer_rows(user, now)
      temps = raw(user, PRINTER_KEY).with_indifferent_access[:temps]
      return [] unless temps.is_a?(Hash)

      temps = temps.with_indifferent_access
      return [] if temps[:nozzle].blank? && temps[:bed].blank?

      at = Time.zone.parse(temps[:updated_at].to_s) if temps[:updated_at].present?
      [{
        device:        "Printer",
        state:         ["nozzle #{temps[:nozzle]}°C", "bed #{temps[:bed]}°C"].join(", "),
        nozzle_target: heating_to(temps[:nozzle_target]),
        bed_target:    heating_to(temps[:bed_target]),
        ago:           (ago_phrase(at, now) if at),
        stale:         (at.nil? || at < now - STALE_AFTER),
      }.compact]
    rescue ArgumentError
      []
    end

    def heating_to(target)
      "#{target}°C" if target.to_f.positive?
    end

    def sensor_state(row)
      return "#{row[:temperature]}°F" if row[:temperature].present?

      row[:state].presence unless MEASURES.include?(row[:state].to_s)
    end

    # One row per zone: the room temperature as the state, and what it's set
    # to beside it. `running` is what the unit is doing this minute (idle,
    # cooling, heating), which is a different fact from the mode it's set to.
    def thermostat_rows(user, now)
      raw(user, THERMOSTAT_KEY).filter_map { |zone, info|
        next unless info.is_a?(Hash)

        row = info.with_indifferent_access
        at  = seen_at(row)
        {
          device:   "#{zone.to_s.titleize} Thermostat",
          state:    ("#{row[:temp]}°F" if row[:temp].present?),
          humidity: row[:humidity].presence,
          mode:     row[:mode].presence,
          setpoint: setpoint_for(row),
          running:  row[:action].presence,
          ago:      (ago_phrase(at, now) if at),
          stale:    (at.nil? || at < now - STALE_AFTER),
        }.compact
      }
    end

    # `heat_cool` has no single target, only a band it holds the room inside,
    # so that mode reads as "66-70". A 0 is a null that went through a cast.
    def setpoint_for(row)
      return "#{row[:low]}-#{row[:high]}" if row[:low].present? && row[:high].present?

      row[:setpoint].presence unless row[:setpoint].to_i.zero?
    end

    # The reading for one device, by name or by anything the household glossary
    # says means that device. "The doggy door" is not what the sensor is called.
    def find(user, phrase)
      rows = for_user(user)
      needle = phrase.to_s.downcase.strip
      return nil if needle.empty?

      exact = rows.detect { |r| r[:device].downcase == needle }
      return exact if exact

      aliased = glossary_name(user, phrase)
      return rows.detect { |r| r[:device].casecmp(aliased).zero? } if aliased

      rows.detect { |r| r[:device].downcase.include?(needle) || needle.include?(r[:device].downcase) }
    end

    # A glossary entry of kind `device` maps household words onto the name the
    # sensor actually reports under.
    def glossary_name(user, phrase)
      term = ::HouseholdGlossaryTerm.lookup(user.chore_household, phrase)
      return nil if term.nil? || !term.kind_device?

      term.meaning.to_s.strip.presence
    end

    def seen_at(row)
      stamp = row[:at]
      return nil if stamp.blank?

      Time.zone.at(stamp.to_f)
    rescue StandardError
      nil
    end

    def ago_phrase(at, now)
      seconds = (now - at).to_i
      case seconds
      when ..90        then "just now"
      when 91..5_400   then "#{(seconds / 60.0).round} min ago"
      when 5_401..(36 * 3_600) then "#{(seconds / 3_600.0).round}h ago"
      else "#{(seconds / 86_400.0).round}d ago"
      end
    end
  end
end
