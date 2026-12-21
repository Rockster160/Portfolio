package com.ardesian.hearth

import org.json.JSONArray
import org.json.JSONObject

// How this tablet describes itself to Home Assistant's MQTT discovery: one
// device of model "Wall Tablet", with a state for each thing it reports, a
// control for each thing Home Assistant can do to it, and two notify entities
// for pushes. Every state is read from the one retained state object, so a
// reading changes by publishing that object again.
object TabletDiscovery {
    const val MODEL = "Wall Tablet"

    // What Home Assistant can send, each on `<base>/set/<name>`.
    val COMMANDS = listOf("screen", "volume", "brightness", "reload", "restart", "message", "speak")

    fun base(id: String) = "familiar/tablet/$id"

    fun configTopic(id: String) = "homeassistant/device/familiar_tablet_$id/config"

    fun availabilityTopic(id: String) = "${base(id)}/availability"

    fun stateTopic(id: String) = "${base(id)}/state"

    fun commandTopic(id: String, name: String) = "${base(id)}/set/$name"

    // The command a message on `topic` is, or null when it isn't one of ours.
    fun commandOf(id: String, topic: String): String? =
        topic.removePrefix("${base(id)}/set/").takeIf { it != topic && it in COMMANDS }

    // Every wall button's press, published by Home Assistant's button relay with
    // the payload Arcana gets for a hass-button (device_name, type, pressed_at).
    // QoS 0 and never retained there, so a tablet that reconnects is never
    // handed a press it missed: a press acted on late would be a second press.
    const val BUTTON_TOPIC = "familiar/button"

    // What the page hears for a press: the `hass_button` event its triggers
    // match by device_name and type. Null when the message isn't a press.
    fun buttonEvent(payload: String, receivedAt: String): JSONObject? {
        val press = try {
            JSONObject(payload)
        } catch (_: Exception) {
            return null
        }
        if (press.optString("device_name").isBlank()) return null
        return JSONObject()
            .put("event_type", BUTTON_EVENT)
            .put("data", press)
            .put("context_id", JSONObject.NULL)
            .put("at", press.optString("pressed_at").ifBlank { receivedAt })
    }

    const val BUTTON_EVENT = "hass_button"

    fun config(id: String, name: String, version: String): JSONObject {
        val state = stateTopic(id)
        fun component(key: String, platform: String, label: String) = JSONObject()
            .put("platform", platform)
            .put("name", label)
            .put("unique_id", "familiar_tablet_${id}_$key")
            .put("availability_topic", availabilityTopic(id))

        fun reading(key: String, platform: String, label: String) =
            component(key, platform, label)
                .put("state_topic", state)
                .put("value_template", "{{ value_json.$key }}")

        fun command(key: String, platform: String, label: String) =
            component(key, platform, label).put("command_topic", commandTopic(id, key))

        val components = JSONObject()
            .put(
                "battery",
                reading("battery", "sensor", "Battery")
                    .put("device_class", "battery")
                    .put("unit_of_measurement", "%")
                    .put("state_class", "measurement"),
            )
            .put(
                "charging",
                // The state carries a JSON boolean, and a binary sensor matches ON and OFF.
                reading("charging", "binary_sensor", "Charging")
                    .put("device_class", "battery_charging")
                    .put("value_template", "{{ 'ON' if value_json.charging else 'OFF' }}"),
            )
            .put(
                "screen",
                reading("screen", "switch", "Screen")
                    .put("command_topic", commandTopic(id, "screen"))
                    .put("icon", "mdi:tablet"),
            )
            .put(
                "in_use",
                reading("in_use", "binary_sensor", "In use")
                    .put("device_class", "occupancy"),
            )
            .put("volume", level(reading("volume", "number", "Volume"), commandTopic(id, "volume"), "mdi:volume-high"))
            .put(
                "brightness",
                level(reading("brightness", "number", "Brightness"), commandTopic(id, "brightness"), "mdi:brightness-6"),
            )
            .put("page", reading("page", "sensor", "Page").put("icon", "mdi:web"))
            .put(
                "wifi",
                reading("wifi", "sensor", "Wi-Fi signal")
                    .put("device_class", "signal_strength")
                    .put("unit_of_measurement", "dBm")
                    .put("state_class", "measurement")
                    .put("entity_category", "diagnostic"),
            )
            .put("reload", command("reload", "button", "Reload").put("icon", "mdi:reload"))
            .put("restart", command("restart", "button", "Restart app").put("device_class", "restart"))
            .put("message", command("message", "notify", "Message").put("icon", "mdi:message-alert"))
            .put("speak", command("speak", "notify", "Speak").put("icon", "mdi:account-voice"))

        return JSONObject()
            .put(
                "device",
                JSONObject()
                    .put("identifiers", JSONArray().put("familiar_tablet_$id"))
                    .put("name", name)
                    .put("manufacturer", "Ardesian")
                    .put("model", MODEL)
                    .put("sw_version", version),
            )
            .put("origin", JSONObject().put("name", "Hearth").put("sw_version", version))
            .put("components", components)
    }

    // A 0-100 slider.
    private fun level(component: JSONObject, commandTopic: String, icon: String) = component
        .put("command_topic", commandTopic)
        .put("min", 0)
        .put("max", 100)
        .put("step", 1)
        .put("mode", "slider")
        .put("unit_of_measurement", "%")
        .put("icon", icon)
}
