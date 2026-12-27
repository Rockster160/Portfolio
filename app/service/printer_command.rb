# A plain-words printer command ("preheat", "move up 5", "home"), carried out
# by the OctoPrint scripts in Home Assistant. The printer is on the house
# network, so HASS is the only way to it, and its scripts are where the loaded
# filament's temperatures and the "don't touch a running job" guards live.
module PrinterCommand
  module_function

  TIMEOUT = 10

  class Unreachable < StandardError; end
  # It was asked and nothing came back in time, so it may or may not have happened.
  class NoAnswer < Unreachable; end

  def command(user, msg)
    num = (msg[/\d+/] || 10).to_i
    case msg
    when /\b(on|pre ?heat|heat|start)\b/
      start(user, :octoprint_preheat)
      "Pre-heating your printer"
    when /\b(off|cool)\b/
      run(user, :octoprint_cool)
      "Cooling your printer"
    when /up and down/
      jog(user, z: num)
      jog(user, z: -num)
      "Moving the print head up and down #{num}mm"
    when /side to side/
      jog(user, x: num)
      jog(user, x: -num)
      "Moving the print head side to side #{num}mm"
    when /back and forth/
      jog(user, y: num)
      jog(user, y: -num)
      "Moving the print head back and forth #{num}mm"
    when /up/
      jog(user, z: num)
      "Moving the print head up #{num}mm"
    when /down/
      jog(user, z: -num)
      "Moving the print head down #{num}mm"
    when /left/
      jog(user, x: -num)
      "Moving the print head left #{num}mm"
    when /right/
      jog(user, x: num)
      "Moving the print head right #{num}mm"
    when /forward/
      jog(user, y: num)
      "Moving the print head forward #{num}mm"
    when /(backward|back)/
      jog(user, y: -num)
      "Moving the print head backward #{num}mm"
    when /(home)/
      run(user, :octoprint_home)
      "Homing printer head"
    when /(cancel|stop)/
      "Sorry, I don't know how to stop the printer yet."
    else
      "Don't know how to #{msg}"
    end
  end

  def jog(user, coords)
    run(user, :octoprint_jog, coords)
  end

  # Waits for the script to finish, so two jogs in a row land in order.
  def run(user, script, variables={})
    post(user, "script/#{script}", variables)
  end

  # Returns as soon as the script is running. Preheat waits up to 45s for a
  # cold printer to connect, which nothing asking for it should sit through.
  def start(user, script)
    post(user, "script/turn_on", { entity_id: "script.#{script}" })
  end

  # Runs a script and hands back what it answered, as a Hash.
  def ask(user, script, variables={}, timeout: TIMEOUT)
    response = post(user, "script/#{script}?return_response", variables, timeout: timeout)
    ::JSON.parse(response.body)["service_response"].to_h
  rescue ::JSON::ParserError
    raise NoAnswer, "Home Assistant didn't say how that went"
  end

  def post(user, service, payload, timeout: TIMEOUT)
    base, headers = connection(user)
    raise Unreachable, "Home Assistant isn't set up, so the printer can't be reached" if base.nil?

    ::Dispel::Devices.one_way(:printer, "the printer command")
    ::RestClient::Request.execute(
      method:       :post,
      url:          "#{base}/api/services/#{service}",
      payload:      payload.to_json,
      headers:      headers,
      open_timeout: TIMEOUT,
      timeout:      timeout,
    )
  rescue ::RestClient::Exceptions::ReadTimeout
    raise NoAnswer, "Home Assistant didn't answer in time"
  rescue ::RestClient::Exception, ::SocketError, ::SystemCallError => e
    raise Unreachable, "Couldn't reach the printer through Home Assistant (#{e.message})"
  end

  # The household member whose Home Assistant connection is set up, the
  # asking person's own first.
  def connection(user)
    ::Dispel::Devices::Hass.connection(owner(user))
  end

  # Whose Home Assistant that is.
  def owner(user)
    return if user.nil?

    ids = [user.id, *user.chore_household_user_ids].uniq
    ids.lazy.map { |id| ::User.find_by(id: id) }.detect { |member|
      ::Dispel::Devices::Hass.connection(member)
    }
  end
end
