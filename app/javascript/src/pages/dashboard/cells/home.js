import { Monitor } from "./monitor";
import { Time } from "./_time";
import { Text } from "../_text";
import { ColorGenerator } from "./color_generator";
import { dash_colors, beep, scaleVal, clamp, shiftTempToColor } from "../vars";

(function () {
  var cell = undefined;
  let flashing = undefined;
  let flash_on = true;

  class Order {
    static _render = true;
    static get render() {
      return this._render;
    }
    static set render(val) {
      this._render = val;
      if (val) {
        renderLines();
      }
    }

    static add(name) {
      cell.amz_socket.send({ action: "change", add: name });
    }

    constructor(data) {
      this._data = { ...data };
    }
    // Immutable properties
    get full_id() {
      return `${this._data.order_id}-${this._data.item_id}`;
    }
    get order_id() {
      return this._data.order_id;
    }
    get item_id() {
      return this._data.item_id;
    }

    // Mutable properties
    get name() {
      return this._data.name;
    }
    set name(val) {
      this._update("name", val);
    }

    get errors() {
      return this._data.errors;
    }
    set errors(val) {
      this._update("errors", val);
    }

    get delivered() {
      return this._data.delivered;
    }
    set delivered(val) {
      this._update("delivered", val);
    }

    get status() {
      return this._data.status;
    }
    set status(val) {
      this._update("status", val);
    }

    get order_id_confirmed() {
      return this._data.order_id_confirmed;
    }
    set order_id_confirmed(val) {
      this._update("order_id_confirmed", val);
    }

    get date() {
      return this._data.date;
    }
    set date(val) {
      this._update("date", val);
    }

    get time_range() {
      return this._data.time_range;
    }
    set time_range(val) {
      this._update("time_range", val);
    }

    get email_ids() {
      return this._data.email_ids;
    }
    set email_ids(val) {
      this._update("email_ids", val);
    }

    // Server-set carrier metadata (read-only from the client's perspective).
    get carrier() {
      return this._data.carrier;
    }
    get tracking_number() {
      return this._data.tracking_number;
    }
    get source() {
      return this._data.source;
    }
    get url() {
      return this._data.url;
    }
    get custom_url() {
      return this._data.custom_url;
    }

    remove() {
      cell.amz_socket.send({
        action: "change",
        order_id: this.order_id,
        item_id: this.item_id,
        remove: true,
      });
    }

    openAmz() {
      // For rows built from an actual "Ordered:" confirmation the order_id is
      // trustworthy — link directly to that order. For rows we only ever saw
      // via Shipped/Delivery emails (S&S subscriptions, orphaned shipments)
      // Amazon's printed id is often a shipment id that opens a partial view,
      // so search Amazon's order history by ASIN instead — always resolves.
      // A user-provided link (from `add … { url: "…" }` or a merge) always wins.
      if (this.custom_url) {
        window.open(this.custom_url, "_blank");
        return;
      }

      // Non-Amazon: prefer the forwarded email (it has the detail I forwarded).
      // Fall back to the carrier tracking page when there's no email — e.g. a
      // UPS update that came in via SMS.
      if (this.carrier && this.carrier !== "amazon") {
        if (this.email_ids && this.email_ids.length > 0) {
          this.openEmails();
        } else if (this.url) {
          window.open(this.url, "_blank");
        }
        // Nothing useful to open (e.g. a UPS SMS with no tracking/email).
        return;
      }

      let url;
      if (this.order_id_confirmed) {
        url =
          "https://www.amazon.com/gp/your-account/order-details?orderID=" +
          this.order_id.replace("#", "");
      } else {
        url =
          "https://www.amazon.com/gp/your-account/order-history?search=" +
          encodeURIComponent(this.item_id);
      }
      window.open(url, "_blank");
    }

    openEmails() {
      this.email_ids?.forEach((id) =>
        window.open(`https://ardesian.com/emails/${id}`, "_blank"),
      );
    }

    _update(prop, newVal, fromSocket = false) {
      const oldVal = this._data[prop];
      if (oldVal !== newVal) {
        this._data[prop] = newVal;
        if (!fromSocket && prop === "name") {
          cell.amz_socket.send({
            action: "change",
            order_id: this.order_id,
            item_id: this.item_id,
            rename: newVal,
          });
        }
        renderLines();
      }
      return oldVal !== newVal;
    }

    updateFromSocket(newData) {
      if ("name" in newData) this._update("name", newData.name, true);
      if ("errors" in newData) this._update("errors", newData.errors, true);
      if ("delivered" in newData)
        this._update("delivered", newData.delivered, true);
      if ("status" in newData) this._update("status", newData.status, true);
      if ("order_id_confirmed" in newData)
        this._update("order_id_confirmed", newData.order_id_confirmed, true);
      if ("date" in newData) this._update("date", newData.date, true);
      if ("time_range" in newData)
        this._update("time_range", newData.time_range, true);
      if ("email_ids" in newData)
        this._update("email_ids", newData.email_ids, true);
      if ("carrier" in newData) this._update("carrier", newData.carrier, true);
      if ("tracking_number" in newData)
        this._update("tracking_number", newData.tracking_number, true);
      if ("source" in newData) this._update("source", newData.source, true);
      if ("url" in newData) this._update("url", newData.url, true);
      if ("custom_url" in newData)
        this._update("custom_url", newData.custom_url, true);
    }
  }

  let flash = function (active) {
    if (active) {
      flashing = flashing || setInterval(renderLines, 400);
    } else {
      clearInterval(flashing);
      flashing = undefined;
    }
  };

  let battery_color_scale = ColorGenerator.colorScale(
    (function () {
      let colors = {};
      colors[dash_colors.red] = 30;
      colors[dash_colors.yellow] = 50;
      colors[dash_colors.green] = 95;
      return colors;
    })(),
  );

  let batteryIcon = function (name, icon) {
    let data = cell.data.device_battery[name];
    if (!data) {
      return Text.grey(icon + "?");
    }
    let val = data.value;
    if (!val) {
      return Text.grey(icon + "?");
    }
    let char = clamp(Math.round(scaleVal(val, 10, 90, 0, 7)), 0, 7);
    let level = "▁▂▃▄▅▆▇█"[char];
    let reported_at = data.time ? new Date(data.time) : new Date(0);
    let is_stale = Time.now() - reported_at > Time.hours(12);
    // Full is blue, at 100 or wherever the device says it's done charging.
    let is_full = data.full || val >= 100;
    let battery_color = is_stale
      ? dash_colors.grey
      : is_full
        ? dash_colors.rocco
        : battery_color_scale(val).hex;
    // The device itself goes yellow while it's on the charger, leaving the
    // level beside it to keep its own color. A stale reading can't say it's
    // still plugged in, so it stays plain.
    let device_icon = data.charging && !is_stale ? Text.yellow(icon) : icon;
    return device_icon + Text.color(battery_color, level);
  };

  function shortAgo(timestamp) {
    const now = Math.floor(Date.now() / 1000);
    const at = parseInt(timestamp);
    if (isNaN(at)) {
      return timestamp;
    }
    const elapsed = now - at;

    const secondsInMinute = 60;
    const secondsInHour = 3600;

    if (elapsed < secondsInMinute) {
      return `${elapsed}s`;
    } else if (elapsed < secondsInHour) {
      const minutes = Math.floor(elapsed / secondsInMinute);
      return `${minutes}m`;
    } else {
      const hours = Math.floor(elapsed / secondsInHour);
      return hours > 99 ? Text.grey("--h") : `${hours}h`;
    }
  }

  // Thermostats — one line for both zones, fed by the `thermostat` crystal
  // that Home Assistant pushes into (`hass-sensor` for the temperature,
  // `hass-hvac` for what the unit is doing).
  //
  // The temperature is read on the same scale as the weather cell and the car,
  // so 68 indoors is the same color as 68 outdoors — one scale for every
  // temperature on the dashboard.
  //
  // The bracket is the setpoint, colored by whether the compressor is ACTUALLY
  // RUNNING (`hvac_action`), not by the mode it's set to. A unit set to cool
  // and sitting idle reads grey, which is the thing worth knowing at a glance.
  let thermostat_running_colors = {
    cooling: dash_colors.lblue,
    heating: dash_colors.red,
  };

  let thermostatChunk = function (label, data) {
    // `at` is epoch SECONDS (the `hass` cache convention), written by both push
    // streams — so it means "last heard from this unit", not "last temperature
    // change". Past two hours the unit has stopped reporting: the numbers are
    // still the last thing it said and stay on screen, but nothing about them
    // is current, so the whole chunk greys out rather than coloring a stale
    // `cooling` as though the AC were running right now.
    let stale = Time.now() - (data?.at || 0) * 1000 > Time.hours(2);
    let temp = data?.temp == null ? null : Math.round(data.temp);
    // `heat_cool` holds the room inside a band rather than at one target, so
    // that mode draws both ends. A 0 is a null that went through a cast.
    let setpoint = "--";
    if (data?.low != null && data?.high != null) {
      setpoint = `${Math.round(data.low)}-${Math.round(data.high)}`;
    } else if (data?.setpoint) {
      setpoint = Math.round(data.setpoint);
    }

    if (temp == null) {
      return Text.grey(`${label} --°[${setpoint}]`);
    }
    if (stale) {
      return Text.grey(`${label} ${temp}°[${setpoint}]`);
    }

    return [
      Text.grey(`${label} `),
      shiftTempToColor(temp),
      Text.color(
        thermostat_running_colors[data.action] || dash_colors.grey,
        `[${setpoint}]`,
      ),
    ].join("");
  };

  // Non-Amazon rows get a colored initial in front of the name ("S:…") so the
  // source is obvious. Amazon/manual rows keep their bare name.
  //
  // One letter, not the carrier's name: this column is the narrowest thing on
  // the dashboard and the NAME is what's worth reading. The color carries as
  // much of the identity as the letter does.
  let carrierLabel = function (carrier) {
    switch (carrier) {
      case "ups":
        return Text.orange("U:");
      case "usps":
        return Text.blue("S:");
      case "fedex":
        return Text.purple("F:");
      case "wayfair":
        return Text.chelsea("W:");
      default:
        return null; // amazon, manual
    }
  };

  let renderLines = function () {
    let lines = [];
    let first_row = [];
    if (cell.data?.garage?.timestamp < Time.ago(Time.hour)) {
      cell.data.garage.state = "unknown";
    }

    if ("state" in (cell.data?.garage || {})) {
      if (cell.data.garage.state == "open") {
        flash(false);
        first_row.push(Text.orange("[ico ti ti-mdi-garage_open]"));
      } else if (cell.data.garage.state == "closed") {
        flash(false);
        first_row.push(Text.green("[ico ti ti-mdi-garage]"));
      } else if (cell.data.garage.state == "between") {
        flash(true);
        if ((flash_on = !flash_on)) {
          first_row.push(Text.yellow("[ico ti ti-mdi-garage_open]"));
          if (cell.data.sound) {
            beep(100, 350, 0.02, "square");
          }
        } else {
          first_row.push(Text.yellow("  "));
        }
      } else {
        flash(false);
        first_row.push(Text.grey(" [ico ti ti-mdi-garage]?"));
      }
      first_row.push(shortAgo(cell.data.garage.timestamp / 1000));
    } else {
      flash(false);
      first_row.push(Text.grey(" [ico ti ti-mdi-garage]?"));
    }

    if (cell.data.camera) {
      ["Doorbell", "Driveway", "Backyard"].forEach((location) => {
        const data = cell.data.camera[location] || { at: "?", type: "?" };
        let typeIcon = Text.grey;
        const locIcon = {
          Doorbell: "[ico ti ti-mdi-door]",
          Driveway: "[ico ti ti-fa-car]",
          Backyard: "[ico ti ti-fae-plant]",
        }[location];
        switch (data.type) {
          case "person":
            typeIcon = Text.lblue;
            break;
          case "pet":
            typeIcon = Text.purple;
            break;
          case "vehicle":
            typeIcon = Text.yellow;
            break;
          case "motion":
            typeIcon = Text.grey;
            break;
        }
        const time = shortAgo(data.at) || "--";

        if (locIcon) {
          first_row.push(typeIcon(` ${locIcon}${time}`));
        }
      });
    }

    // Bank balance (from the `bank` crystal) — floored to the thousand and
    // suffixed with "k" (e.g. 14,798 → "14k"). Occupies the slot the Storage
    // camera used to hold.
    let amount = cell.data.bank?.amount;
    if (amount != null && amount !== "" && !isNaN(Number(amount))) {
      first_row.push(Text.green(` [ico ti ti-fa-bank]${Math.floor(Number(amount) / 1000)}k`));
    } else {
      first_row.push(Text.grey(" [ico ti ti-fa-bank]?"));
    }

    // Bins location (the `Bins` enchantment's place, fed by the HASS driveway
    // camera check): at the curb (out) vs. back by the house. Same line as the
    // bank/cameras.
    let bins = cell.data.bins?.location;
    if (bins === "curb") {
      first_row.push(Text.orange(" [ico ti ti-fa-trash]Curb"));
    } else if (bins === "house") {
      first_row.push(Text.green(" [ico ti ti-fa-home]Home"));
    } else {
      first_row.push(Text.grey(" [ico ti ti-fa-trash]?"));
    }

    lines.push(Text.center(first_row.join("")));

    lines.push(
      Text.center(
        [
          thermostatChunk("M", cell.data.thermostats.main),
          thermostatChunk("U", cell.data.thermostats.upstairs),
        ].join("  "),
      ),
    );

    let battery_icons = {
      phone: "[ico ti ti-fa-mobile_phone]",
      watch: "[ico ti ti-oct-watch]",
      airpods: "[ico ti ti-mdi-headphones]",
      mac: "[ico ti ti-mdi-laptop_mac]",
      ipad: "[ico ti ti-mdi-tablet_ipad]",
      pencil: "[ico ti ti-mdi-pencil]",
      trackpad: "[ico ti ti-mdi-mouse]",
    };
    let battery_line = [];
    for (let [name, icon] of Object.entries(battery_icons)) {
      // Check last updated
      battery_line.push(batteryIcon(name, icon));
    }
    lines.push(Text.center(battery_line.join(" ")));

    cell.data.orders.forEach(function (order, idx) {
      let delivery = Text.grey("?");
      let name = order.name || Text.grey("?");

      if (order.errors?.length > 0) {
        name = Text.red(name);
      }

      if (order.status === "cancelled") {
        delivery = Text.red("CANC");
      } else if (order.status === "declined") {
        delivery = Text.red("DECL");
      } else if (order.delivered) {
        // Detect if previously NOT delivered, and if so- beep
        delivery = Text.green("✓");
      } else if (order.date) {
        delivery = Text.magenta(
          order.date.toLocaleString("en-us", {
            weekday: "short",
            month: "short",
            day: "numeric",
          }),
        );

        let delivery_date = order.date.getTime();
        if (Time.beginningOfDay() > delivery_date) {
          delivery = Text.orange("Delayed?");
        } else if (Time.beginningOfDay() + Time.day() > delivery_date) {
          delivery = Text.green(order.time_range ? order.time_range : "Today");
        } else if (Time.beginningOfDay() + Time.days(2) > delivery_date) {
          delivery = Text.yellow("Tmrw");
        } else if (Time.beginningOfDay() + Time.days(6) > delivery_date) {
          delivery = Text.blue(
            order.date.toLocaleString("en-us", { weekday: "short" }),
          );
        }
      }

      let label = carrierLabel(order.carrier);
      let display = label ? label + name : name;
      lines.push(Text.justify(idx + 1 + ". " + display, delivery));
    });

    cell.lines(lines);
  };
  setInterval(renderLines, Time.second());

  let getGarage = function () {
    cell.recent_garage = false;
    cell.garage_monitor?.resync();

    // If no response within 10 seconds, forget the current state
    clearTimeout(cell.garage_timeout);
    cell.garage_timeout = setTimeout(function () {
      cell.garage_monitor?.resync();
      console.log("Timed out waiting for garage response");
      cell.data.garage.state = "unknown";
      renderLines();
    }, Time.seconds(10));
  };

  let subscribeWebsockets = function () {
    cell.amz_socket = new CellWS(
      cell,
      Server.socket("AmzUpdatesChannel", function (msg) {
        Order.render = false;
        this.flash();

        const currentOrders = cell.data.orders || [];
        const updatedOrders = [];
        msg.forEach((order_data) => {
          if (order_data.delivery_date) {
            let [year, month, day, ...tz] =
              order_data.delivery_date.split(/-| /);
            let date = new Date(0);
            date.setFullYear(year, parseInt(month) - 1, day);
            if (order_data.time_range) {
              let meridian = order_data.time_range.match(/([^\d]*?)$/)[1];
              let hour = parseInt(
                order_data.time_range.match(/(\d+)[^\d]*?$/)[1],
              );
              if (meridian == "pm") {
                hour += 12;
              }
              date.setHours(hour);
            }
            order_data.date = date;
          }

          let existing = currentOrders.find(
            (o) => o.full_id === `${order_data.order_id}-${order_data.item_id}`,
          );
          if (existing) {
            existing.updateFromSocket(order_data);
            updatedOrders.push(existing);
          } else {
            updatedOrders.push(new Order(order_data));
          }
        });
        this.data.orders = updatedOrders.sort((a, b) => {
          // delivered status takes priority
          if (b.delivered - a.delivered !== 0) {
            return b.delivered - a.delivered;
          }
          return a.date - b.date;
        });
        Order.render = true;
      }),
    );
    cell.amz_socket.send({ action: "request" });

    cell.device_battery_socket = new CellWS(
      cell,
      Server.socket("DeviceBatteryChannel", function (msg) {
        this.flash();
        cell.data.device_battery = msg || {};
        renderLines();
      }),
    );
    cell.device_battery_socket.send({ action: "request" });

    cell.garage_monitor = Monitor.subscribe("garage", {
      connected: function () {
        console.log("socket Connected");
        setTimeout(function () {
          cell.garage_monitor?.resync();
        }, 1000);
        // can also set the arrow?
        // this.send({ request: "open" })
        // this.send({ request: "close" })
        // this.send({ request: "toggle" })
      },
      disconnected: function () {
        console.log("socket Disconnected");
        cell.data.garage.state = "unknown";
        renderLines();
      },
      received: function (data) {
        clearTimeout(cell.garage_timeout);
        cell.flash();
        if (data.loading) {
        } else {
          cell.data.camera = data.data?.camera || {};
          cell.data.garage.timestamp = data.timestamp * 1000;
          let msg = data.result || "";
          if (
            msg.includes("[ico mdi-garage font-size: 100px; color: green;]")
          ) {
            cell.data.garage.state = "closed";
          } else if (msg.includes("yellow; animation: 1s infinite blink")) {
            cell.data.garage.state = "between";
          } else if (
            msg.includes(
              "[ico mdi-garage_open font-size: 100px; color: orange;]",
            )
          ) {
            cell.data.garage.state = "open";
          } else {
            cell.data.garage.state = "unknown";
          }
          renderLines();
        }
      },
    });

    // Bank balance, bins location and both thermostats ride their own
    // lightweight monitor so the HASS sensors feeding them can refresh just
    // this data without re-running the heavier garage cell.
    //
    // The thermostats push rather than poll: Home Assistant fires at every
    // reading and every compressor/fan move, so nothing here asks on a timer.
    cell.home_extras_monitor = Monitor.subscribe("home_extras", {
      connected: function () {
        setTimeout(function () {
          cell.home_extras_monitor?.resync();
        }, 1000);
      },
      received: function (data) {
        if (data.loading) {
          return;
        }
        cell.flash();
        cell.data.bank = data.data?.bank || {};
        cell.data.bins = data.data?.bins || {};
        cell.data.thermostats = data.data?.thermostats || {};
        renderLines();
      },
    });

    // Anything typed into this cell that isn't an order or the garage is a
    // spoken command — thermostat commands included.
    cell.speak_socket = new CellWS(
      cell,
      Server.socket("IncantationChannel", function () {}),
    );
  };

  cell = Cell.register({
    title: "Home",
    refreshInterval: Time.hour(),
    wrap: false,
    flash: false,
    data: {
      sound: false,
      device_battery: {},
      orders: [],
      garage: { state: "unknown", timestamp: 0 },
      camera: { Backyard: {}, Driveway: {}, Doorbell: {} },
      bank: {},
      bins: {},
      thermostats: {},
    },
    onload: subscribeWebsockets,
    reloader: function () {
      getGarage();
      renderLines();
      // Update times? "1 minute ago", etc...
    },
    started: function () {
      cell.amz_socket.reopen();
      cell.device_battery_socket.reopen();
      cell.speak_socket.reopen();
    },
    stopped: function () {
      cell.amz_socket.close();
      cell.device_battery_socket.close();
      cell.speak_socket.close();
    },
    commands: {
      quiet: function () {
        cell.data.sound = !cell.data.sound;
      },
      open: function (idx) {
        if (idx) {
          let order = cell.data.orders[parseInt(idx) - 1];
          order?.email_ids?.forEach((id) =>
            window.open(`https://ardesian.com/emails/${id}`, "_blank"),
          );
        }
      },
    },
    oncontextmenu: function (evt, ctx) {
      if (ctx.lineIndex == null || ctx.charIndex == null) return;
      const rawLine = this.lines()[ctx.lineIndex];
      if (!rawLine) return;

      const numMatch = rawLine.match(/^\d+\.\s/);
      if (!numMatch) return;
      if (ctx.charIndex >= numMatch[0].length) return;

      const order = cell.data.orders[parseInt(numMatch[0]) - 1];
      if (!order) return;

      evt.preventDefault();
      order.remove();
    },
    command: function (msg) {
      // "2+4" — merge item #4 into item #2 (target keeps its name/basic info,
      // adopts #4's tracking/shipping). Must run BEFORE the numeric branch,
      // since "2+4" starts with a digit.
      const mg = msg.trim().match(/^(\d+)\s*\+\s*(\d+)$/);
      if (mg) {
        const target = this.data.orders[parseInt(mg[1]) - 1];
        const source = this.data.orders[parseInt(mg[2]) - 1];
        if (target && source && target !== source) {
          cell.amz_socket.send({
            action: "change",
            merge: true,
            order_id: target.order_id,
            item_id: target.item_id,
            from_order_id: source.order_id,
            from_item_id: source.item_id,
          });
        }
        return;
      }

      if (/^-?\d+/.test(msg) && parseInt(msg.match(/\d+/)[0]) < 30) {
        var num = parseInt(msg.match(/\d+/)[0]);
        let order = this.data.orders[num - 1];
        if (!order) {
          return;
        }

        if (/^-\d+/.test(msg)) {
          // Use - to remove item
          order.remove();
        } else if (/^\d+\s*$/.test(msg)) {
          // No words means open the order
          order.openAmz();
        } else if (/^\d+\s*o\b$/.test(msg)) {
          // "o" means open the email
          order.openEmails();
        } else {
          // Rename the order
          order.name = msg.replace(/^\d+\s*/, "");
        }
      } else if (/^add\b/i.test(msg)) {
        // Add item to AMZ deliveries
        Order.add(msg.replace(/^add\s*/i, ""));
      } else if (/\b(open|close|toggle|garage)\b/.test(msg)) {
        // Garage Cell moves the door through Home Assistant; a bare "garage"
        // carries no direction and toggles.
        let direction = msg.match(/\b(open|close|toggle)\b/)?.[0] || "toggle";
        cell.garage_monitor.execute({ direction: direction });
      } else {
        // Everything else is a spoken command. Thermostat phrasings land on
        // the `Thermostat Command` spell, which runs ahead of the Incantation
        // action chain — so "cool upstairs" and "set the house to 72" work
        // here exactly as they do over SMS or Alexa.
        cell.speak_socket.send({ action: "command", words: msg });
      }
    },
  });
})();
