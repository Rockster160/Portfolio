import { Text } from "../_text"
import { Time } from "./_time"
import { shiftTempToColor, dash_colors, single_width } from "../vars"

(function() {
  let cell = undefined

  // Action label for the drive-status line. Contact name > city > coords.
  // No verb prefix — the shift (P/D/R/N) rendered between the lock and pin
  // icons carries the moving/stopped state already.
  let driveLabel = function(data) {
    let place = data.location?.name
    if (place) { return place }
    let lat = data.location?.lat, lng = data.location?.lng
    if (lat != null && lng != null) {
      return lat.toFixed(2) + "," + lng.toFixed(2)
    }
    return ""
  }

  // Route line: shown when navigation has an active destination. Prefers the
  // resolved contact/city name, falls back to the raw address, then coords.
  let routeLabel = function(data) {
    let trip = data.trip
    if (!trip) { return "" }
    let dest = trip.destination
    let label = dest?.name || dest?.address
    if (!label && dest?.lat != null && dest?.lng != null) {
      label = dest.lat.toFixed(2) + "," + dest.lng.toFixed(2)
    }
    if (!label) { return "" }
    let suffix = ""
    if (trip.minutes_to_arrival != null) {
      // The countdown is as old as the report that carried it, so the arrival
      // is anchored there and the minutes left are counted from now.
      let reported = trip.countdown_ts ? Time.at(trip.countdown_ts).getTime() : Date.now()
      let arrival = reported + Time.minutes(trip.minutes_to_arrival)
      let eta = Time.asData(arrival)
      let left = Math.max(0, Math.round((arrival - Date.now()) / Time.minutes(1)))
      suffix = " " + Text.grey("(" + left + "[ico ti ti-fa-clock_o]/ETA:" + eta.hour + ":" + eta.minute + ")")
    }
    return "→ " + label + suffix
  }

  let isOpen = function(v) {
    return v === true || v === 1
  }

  let renderLines = function() {
    let lines = [], data = cell.data.car
    let topchar = cell.data.loading ? "[ico ti ti-fa-spinner ti-spin]" : "  "
    // Home proxy unreachable — surface a disconnect indicator in the top-left
    // slot. Takes priority over the (blank) idle char; never collides with the
    // loading spinner since we're not loading while unreachable, and it also
    // survives the [NOT CHARGING] center-override below (which keeps topchar).
    if (cell.data.proxy_unreachable) {
      topchar = Text.red("[ico ti ti-fa-unlink]")
    } else if (cell.data.error) {
      topchar = Text.red("(!)")
    }
    let plugged = data.charging?.state && data.charging.state != "Disconnected"
    let topright = plugged ? Text.yellow("[ico ti ti-fa-bolt]") : "  "
    let topline = Text.justify(topchar, topright)
    // Unplugged only matters where it can be plugged in.
    if (data.charging?.state == "Disconnected" && data.location?.home) {
      topline = Text.center(Text.red("[NOT CHARGING]"))
      topline = topchar + topline.slice(Text.clean(topchar).length)
    }
    lines.push(topline)

    let status_pieces = []
    if (data.climate?.inside_f != null) {
      status_pieces.push(shiftTempToColor(data.climate.inside_f))
    }
    status_pieces.push(Text.yellow((data.battery?.pct ?? "?") + "%"))
    let miles = data.battery?.range_mi != null ? Math.floor(data.battery.range_mi) : "?"
    status_pieces.push(Text.yellow(miles + "m"))
    lines.push(Text.center(status_pieces.join(" | ")))

    let speed = data.drive?.speed_mph || 0
    if (data.charging?.active && data.charging.eta_min > 0 && data.charging.rate_mph > 0 && !(speed > 0)) {
      let charging_text = "Full: " + data.charging.eta_min + "min | [ico ti ti-weather-lightning]" + data.charging.rate_mph + "mph"
      lines.push(Text.center(Text.yellow(charging_text)))
    } else {
      lines.push("")
    }

    lines.push("")
    let opens = []
    if (data.doors) {
      if (isOpen(data.doors.frunk))           { opens.push("Frunk") }
      if (isOpen(data.doors.driver_front))    { opens.push("FDD") }
      if (isOpen(data.doors.passenger_front)) { opens.push("FPD") }
      if (isOpen(data.doors.driver_rear))     { opens.push("RDD") }
      if (isOpen(data.doors.passenger_rear))  { opens.push("RPD") }
      if (isOpen(data.doors.trunk))           { opens.push("Trunk") }
    }
    if (data.windows) {
      if (isOpen(data.windows.driver_front))    { opens.push("FDW") }
      if (isOpen(data.windows.passenger_front)) { opens.push("FPW") }
      if (isOpen(data.windows.driver_rear))     { opens.push("RDW") }
      if (isOpen(data.windows.passenger_rear))  { opens.push("RPW") }
    }
    lines.push(opens.length > 0 ? Text.center("Open: " + opens.join(",")) : "")

    if (data.climate?.hvac_on) {
      let climate_text = "Climate: "
      climate_text += Text.green("[ON] ")
      if (data.climate.set_f != null) {
        climate_text += shiftTempToColor(data.climate.set_f)
      }
      lines.push(Text.center(climate_text))
    } else {
      lines.push(Text.center(Text.grey("[OFF]")))
    }

    let lock = data.doors?.locked ? "[ico ti ti-fa-lock]" : "[ico ti ti-fa-unlock]"
    let shift = data.drive?.shift || ""
    let drive_text = lock
    if (shift) { drive_text += shift }
    drive_text += "[ico ti ti-oct-location]" + driveLabel(data)
    if (speed > 0) {
      drive_text += " [ico ti ti-mdi-speedometer]" + speed + "mph"
    }
    lines.push(Text.center(Text.grey(drive_text)))

    let route = routeLabel(data)
    lines.push(route ? Text.center(Text.grey(route)) : "")

    let notify = cell.data.sleeping ? Text.grey("[sleep]") : ""
    notify = cell.data.forbidden ? Text.orange("[AUTH]") : notify
    // Left: how long since Tesla said anything at all, condensed ("4m").
    // Right: when the car last moved or changed gear — a parked car keeps
    // streaming, so updated_at alone reads "just now" in the driveway all day.
    let heard = Text.grey(data.updated_at ? Time.durationFigs(Date.now() - Time.at(data.updated_at).getTime(), 1) : "?")
    let left = [heard, notify].filter(Boolean).join(" ")
    let changed = Math.max(data.location?.moved_at || 0, data.drive?.shifted_at || 0)
    lines.push(Text.justify(left, Time.timeago(changed)))

    cell.lines(lines)
  }

  let clamp = function(min, max, val) {
    return [min, max, val].sort(function(a, b) { return a - b })[1]
  }

  let resetTimeout = function(time) {
    clearTimeout(cell.data.refresh_timer)
    cell.data.refresh_timer = setTimeout(function() {
      cell.commands.run("update")
    }, time)
  }

  cell = Cell.register({
    title: "Tesla",
    text: "Loading...",
    flash: false,
    refreshInterval: Time.second(),
    reloader: function() { renderLines() },
    onload: function() {
      this.data.refresh_timer = undefined
      this.data.loading = true
      this.data.car = this.data.car || {}

      renderLines()
      cell.commands.run("update")
    },
    stopped: function() {
      clearTimeout(this.data.refresh_timer)
      this.data.loading = false
      renderLines()
    },
    socket: Server.socket("TeslaChannel", function(msg) {
      this.data.sleeping = msg.sleeping
      this.data.forbidden = msg.forbidden
      this.data.proxy_unreachable = msg.proxy_unreachable
      this.data.error = msg.error
      if (msg.loading) {
        this.data.loading = true
        renderLines()
        return
      }

      this.data.loading = false
      this.data.car = msg

      let refresh_next
      let car = this.data.car
      let moving = car.drive?.moving === true
      if (car.climate?.hvac_on || moving) {
        refresh_next = Time.minute(5)
      } else if (car.charging?.active) {
        let eta_minutes = clamp(parseInt(car.charging.eta_min) || 10, 1, 10)
        refresh_next = Time.minutes(eta_minutes)
      } else {
        refresh_next = Time.hour()
      }

      resetTimeout(refresh_next)

      renderLines()
      this.flash()
    }),
    command: function(text) {
      let [cmd, ...params] = text.split(" ")
      cell.commands.run(cmd, params.join(" "))
    },
    commands: {
      run: function(cmd, params) {
        cell.data.loading = true
        renderLines()
        cell.ws.send({ action: "command", command: cmd, params: params })
      },
      update: function() { cell.commands.run("update") },
      on: function() { cell.commands.run("on") },
      off: function() { cell.commands.run("off") },
      boot: function() { cell.commands.run("boot") },
      frunk: function() { cell.commands.run("frunk") },
      temp: function(val) { cell.commands.run("temp", val) },
      heat: function() { cell.commands.run("heat") },
    },
  })
})()
