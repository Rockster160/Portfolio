module Familiar
  # The flash a button gives on every press, which Home Assistant owns: its
  # `press_flash_set` script keeps one setting per button on the Pi, and the
  # press reads it from memory there, so a press never waits on this app. A
  # button never set here flashes the usual purple on the usual lights.
  #
  # Only the keys sent change on the Pi: `enabled` switches the flash, `flash`
  # names the lights it uses, and `flash: nil` puts back the usual ones.
  module ButtonFlash
    module_function

    SERVICE = "script/press_flash_set".freeze
    TIMEOUT = 5
    OFF = %w[off none no false].freeze
    USUAL = %w[on usual default normal purple true].freeze
    DEVICE_RX = /\Ahass-button:device_name::"([^"]+)"/
    OFF_SETTING = { enabled: false }.freeze
    # A spell that lights a notification light: one of the notification
    # lights by entity, or the house's notification flash script.
    LIGHTS_RX = /light\.\w*notification|notification_flash/

    # What `set_command`'s `flash` asks for, as the keys the script takes:
    # "off", "usual", or the places and light ids it should flash instead.
    def setting(said)
      words = said.to_s.squish
      return if words.blank?
      return { enabled: false } if OFF.include?(words.downcase)
      return { enabled: true, flash: nil } if USUAL.include?(words.downcase)

      { enabled: true, flash: words.split(/\s*,\s*|\s+and\s+/i).compact_blank }
    end

    # Whether any of a key's items casts a spell that flashes a light.
    def flashes?(user, items)
      names = Array(items).filter_map { |item|
        item.to_h.deep_stringify_keys.dig("payload", "name").to_s.downcase.presence
      }
      return false if names.empty?

      spells = user.spells.active.where("LOWER(name) IN (?)", names)
      spells.pluck(:code).any? { |code| code.to_s.match?(LIGHTS_RX) }
    end

    # The device a button key's presses arrive under, from its attunement.
    def device(attunement)
      attunement.to_s[DEVICE_RX, 1]
    end

    # `set_command` asked only to change the flash, on a button by its name or
    # on a key that runs from one. What the button does stays as it is.
    def confirm_alone(user, payload, setting)
      if payload[:button].present?
        attunement = Commands.button_attunement(user, payload[:button], nil)
        key = Commands.key_on(user, attunement) || device(attunement)
      else
        key = Commands.key(user, payload[:key])
        raise "#{payload[:key].to_s.inspect} isn't a button or a key - name the button" if key.nil?

        attunement = Commands.slots(user).to_h[key]
      end
      name = device(attunement)
      raise "the press flash belongs to a button, and #{key} doesn't run from one" if name.nil?

      {
        summary:  "Set **#{name}**'s flash?",
        resolved: {
          key:           key,
          items:         Commands.items(user, key),
          flash_only:    true,
          flash_device:  name,
          flash_setting: setting,
        },
      }
    end

    def phrase(setting)
      setting = setting.to_h.with_indifferent_access
      return "no press flash" if setting[:enabled] == false
      return "the usual press flash" if setting[:flash].blank?

      "press flash on #{Array(setting[:flash]).to_sentence}"
    end

    # Sends the setting, and gives back what the Pi now holds for the button.
    # A place with no notification light, or a device it doesn't know, comes
    # back refused with the reason.
    def set!(user, device, setting)
      base, headers = ::Dispel::Devices::Hass.connection(user)
      raise "Home Assistant isn't set up on this account, so the flash can't change" if base.nil?

      response = ::RestClient::Request.execute(
        method:       :post,
        url:          "#{base}/api/services/#{SERVICE}?return_response",
        payload:      setting.to_h.merge(device: device).to_json,
        headers:      headers,
        open_timeout: TIMEOUT,
        timeout:      TIMEOUT,
      )
      reply = JSON.parse(response.body.presence || "{}")
      reply = reply.is_a?(Hash) ? reply.fetch("service_response", reply).to_h : {}
      raise "Home Assistant kept #{device}'s flash as it was: #{reply["error"]}" if reply["ok"] == false

      reply
    rescue ::RestClient::ExceptionWithResponse => e
      raise "Home Assistant answered #{e.http_code} when setting #{device}'s flash" if e.http_code

      raise "Home Assistant didn't answer when setting #{device}'s flash"
    rescue ::RestClient::Exception, SystemCallError, SocketError, JSON::ParserError
      raise "couldn't reach Home Assistant to set #{device}'s flash"
    end
  end
end
