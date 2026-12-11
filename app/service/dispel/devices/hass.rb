module Dispel
  module Devices
    # Home Assistant, reached the way the HASS sigils reach it: a POST to
    # `/api/services/<domain>/<service>` with an `entity_id`. Reading a state is
    # a cheap GET, so every write through `Universal.request` reads first.
    #
    # Only domains with a state that one service call can set again are
    # dispellable. A script, a scene, a button press, an IR code has no state to
    # return to and is recorded as one-way.
    #
    # The token is never stored. Putting a state back reads it, and the Pi's
    # address, from the same crystals the sigils use, on the account the
    # request ran as.
    module Hass
      module_function

      TYPE = "hass".freeze
      SERVICE_RX = %r{\A(?<base>https?://[^/]+)/api/services/(?<domain>[a-z_]+)/(?<service>[a-z_]+)}
      READ_TIMEOUT = 2
      # The attributes that are part of "the state" for each domain, beside the
      # state itself.
      ATTRIBUTES = {
        "light"         => %w[brightness],
        "fan"           => %w[percentage],
        "cover"         => %w[current_position],
        "climate"       => %w[temperature],
        "switch"        => [],
        "input_boolean" => [],
        "lock"          => [],
      }.freeze
      # How far a reading can sit from what was asked for and still be it: a
      # dimmer lands a step either side of the brightness it was given.
      TOLERANCE = 3

      # Wraps a `Universal.request`. The request always goes out, whatever
      # happens here.
      def around(user, method, url, params, headers, &)
        call = service_call(method, url, params) if ::Interaction.current
        return yield if call.nil?
        return one_way(call, &) unless ATTRIBUTES.key?(call[:domain])

        befores = call[:entities].index_with { |entity| read(call[:base], entity, headers) }
        response = yield
        befores.each { |entity, before|
          next if before.nil?

          after = expected(call, before) || read(call[:base], entity, headers)
          next if after.nil? || same?(before, after)

          id = "#{user.id}:#{entity}"
          Devices.record(TYPE, id, before: before, after: after, label: before["name"])
        }
        response
      end

      def revert(effect)
        owner_id, entity = effect.target_id.to_s.split(":", 2)
        owner = ::User.find_by(id: owner_id)
        base, headers = connection(owner)
        return [:skipped, "Kept the #{effect.title}, Home Assistant isn't set up"] if base.nil?

        current = read(base, entity, headers)
        return [:skipped, "Kept the #{effect.title}, couldn't reach Home Assistant"] if current.nil?
        unless same?(current, effect.after)
          return [:skipped, "Kept the #{effect.title}, changed since"]
        end

        write(base, entity, effect.before, headers)
        Devices.record(
          TYPE, effect.target_id, before: current, after: effect.before, label: effect.label
        )
        :applied
      end

      def service_call(method, url, params)
        return unless method.to_s.casecmp?("post")

        match = SERVICE_RX.match(url.to_s)
        return if match.nil?

        data = params.to_h.stringify_keys
        entities = Array(data["entity_id"]).flatten.map(&:to_s).compact_blank
        return if entities.empty?

        {
          base:     match[:base],
          domain:   match[:domain],
          service:  match[:service],
          entities: entities,
          data:     data,
        }
      end

      def one_way(call)
        response = yield
        name = call[:entities].first.split(".").last.tr("_", " ")
        label = (
          case call[:domain]
          when "script" then "the #{name} script"
          when "button" then "the #{name} button press"
          else "the #{call[:domain].tr("_", " ")} #{call[:service].tr("_", " ")}"
          end
        )
        Devices.one_way(TYPE, label)
        response
      end

      # The state the call leaves behind, worked out from the call rather than
      # read back: a cover takes half a minute to get where it was sent, and
      # a dispel compares against where it was SENT.
      def expected(call, before)
        data = call[:data]
        state = (
          case call[:service]
          when "turn_on", "open_cover", "unlock" then on_word(call[:domain], true)
          when "turn_off", "close_cover", "lock" then on_word(call[:domain], false)
          when "toggle" then on_word(call[:domain], before["state"] != on_word(call[:domain], true))
          when "set_percentage" then data["percentage"].to_i.positive? ? "on" : "off"
          when "set_cover_position" then data["position"].to_i.positive? ? "open" : "closed"
          when "set_hvac_mode" then data["hvac_mode"].to_s
          when "set_temperature" then data["hvac_mode"].presence || before["state"]
          end
        )
        return if state.nil?

        after = { "name" => before["name"], "state" => state }
        after["brightness"] = brightness(data) if call[:domain] == "light" && state == "on"
        after["percentage"] = data["percentage"].to_i if data.key?("percentage")
        after["current_position"] = position(call, data) if call[:domain] == "cover"
        after["temperature"] = data["temperature"].to_f if data.key?("temperature")
        after.compact
      end

      def on_word(domain, on)
        case domain
        when "cover" then on ? "open" : "closed"
        when "lock" then on ? "unlocked" : "locked"
        else on ? "on" : "off"
        end
      end

      def brightness(data)
        return data["brightness"].to_i if data.key?("brightness")

        (data["brightness_pct"].to_f * 255 / 100).round if data.key?("brightness_pct")
      end

      def position(call, data)
        case call[:service]
        when "open_cover" then 100
        when "close_cover" then 0
        when "set_cover_position" then data["position"].to_i
        end
      end

      def same?(current, after)
        after.to_h.except("name").all? { |key, value|
          now = current[key]
          numeric = value.is_a?(Numeric) && now.is_a?(Numeric)
          numeric ? (now - value).abs <= TOLERANCE : now.to_s == value.to_s
        }
      end

      # `{ name, state, <attributes> }`, or nil when it can't be read.
      def read(base, entity, headers)
        res = ::RestClient::Request.execute(
          method:       :get,
          url:          "#{base}/api/states/#{entity}",
          headers:      headers,
          open_timeout: READ_TIMEOUT,
          timeout:      READ_TIMEOUT,
        )
        body = ::JSON.parse(res.body)
        attributes = body["attributes"].to_h
        domain = entity.split(".").first
        state = {
          "name"  => attributes["friendly_name"].presence || entity,
          "state" => body["state"],
        }
        ATTRIBUTES.fetch(domain, []).each { |key|
          state[key] = attributes[key] unless attributes[key].nil?
        }
        state
      rescue StandardError => e
        Rails.logger.info(
          "[Dispel::Devices::Hass] couldn't read #{entity}: #{e.class}: #{e.message}",
        )
        nil
      end

      def write(base, entity, state, headers)
        domain = entity.split(".").first
        restore_calls(domain, entity, state).each { |service, body|
          ::RestClient.post("#{base}/api/services/#{domain}/#{service}", body.to_json, headers)
        }
      end

      # The service calls that land an entity in `state`.
      def restore_calls(domain, entity, state)
        on = state["state"] == on_word(domain, true)
        target = { entity_id: entity }
        case domain
        when "light"
          return [[:turn_off, target]] unless on

          [[:turn_on, target.merge({ brightness: state["brightness"] }.compact)]]
        when "fan"
          return [[:turn_off, target]] unless on

          percentage = state["percentage"]
          return [[:turn_on, target]] if percentage.nil?

          [[:set_percentage, target.merge(percentage: percentage)]]
        when "cover"
          position = state["current_position"]
          return [[:set_cover_position, target.merge(position: position)]] if position

          [[on ? :open_cover : :close_cover, target]]
        when "lock" then [[on ? :unlock : :lock, target]]
        when "climate"
          calls = [[:set_hvac_mode, target.merge(hvac_mode: state["state"])]]
          temperature = state["temperature"]
          calls << [:set_temperature, target.merge(temperature: temperature)] if temperature
          calls
        else [[on ? :turn_on : :turn_off, target]]
        end
      end

      # Where the Pi is and the token to reach it, off the account the request
      # ran as - the same `local_ip` and `envs.hass.auth` caches the HASS POST
      # function reads.
      def connection(owner)
        return if owner.nil?

        ip = owner.crystals.get(:local_ip).to_s.presence
        auth = owner.crystals.get(:envs).to_h.with_indifferent_access.dig(:hass, :auth).presence
        return if ip.nil? || auth.nil?

        headers = { "Authorization" => "Bearer #{auth}", content_type: "application/json" }
        ["http://#{ip}:8123", headers]
      end
    end
  end
end
