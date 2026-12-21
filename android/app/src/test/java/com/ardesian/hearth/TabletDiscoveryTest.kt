package com.ardesian.hearth

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TabletDiscoveryTest {
    private val config = TabletDiscovery.config("ab12cd34", "Kitchen Tablet", "1.0.3")
    private val components = config.getJSONObject("components")

    @Test
    fun `announces one Wall Tablet device named for the tablet`() {
        val device = config.getJSONObject("device")
        assertEquals("Wall Tablet", device.getString("model"))
        assertEquals("Kitchen Tablet", device.getString("name"))
        assertEquals("familiar_tablet_ab12cd34", device.getJSONArray("identifiers").getString(0))
    }

    @Test
    fun `battery level and charging are each their own entity`() {
        val battery = components.getJSONObject("battery")
        assertEquals("sensor", battery.getString("platform"))
        assertEquals("battery", battery.getString("device_class"))
        assertEquals("{{ value_json.battery }}", battery.getString("value_template"))
        assertEquals(false, battery.has("json_attributes_topic"))

        val charging = components.getJSONObject("charging")
        assertEquals("binary_sensor", charging.getString("platform"))
        assertEquals("battery_charging", charging.getString("device_class"))
        assertEquals("{{ 'ON' if value_json.charging else 'OFF' }}", charging.getString("value_template"))
    }

    @Test
    fun `every component goes unavailable with the tablet`() {
        components.keys().forEach { key ->
            assertEquals("familiar/tablet/ab12cd34/availability", components.getJSONObject(key).getString("availability_topic"))
        }
    }

    @Test
    fun `each control listens on its own command topic`() {
        listOf("screen", "volume", "brightness", "reload", "restart", "message", "speak").forEach { key ->
            assertEquals("familiar/tablet/ab12cd34/set/$key", components.getJSONObject(key).getString("command_topic"))
        }
        assertEquals("notify", components.getJSONObject("message").getString("platform"))
        assertEquals("switch", components.getJSONObject("screen").getString("platform"))
    }

    @Test
    fun `only its own command topics are commands`() {
        assertEquals("message", TabletDiscovery.commandOf("ab12cd34", "familiar/tablet/ab12cd34/set/message"))
        assertNull(TabletDiscovery.commandOf("ab12cd34", "familiar/tablet/other/set/message"))
        assertNull(TabletDiscovery.commandOf("ab12cd34", "familiar/tablet/ab12cd34/set/format"))
    }

    @Test
    fun `a button press reaches the page as the hass_button event, as of when it was pressed`() {
        val payload = """{"device_name":"Whisper Nap Button","type":"single","pressed_at":"2026-12-16T18:00:01Z"}"""
        val event = TabletDiscovery.buttonEvent(payload, "2026-12-16T18:00:09Z")!!
        assertEquals("hass_button", event.getString("event_type"))
        assertEquals("Whisper Nap Button", event.getJSONObject("data").getString("device_name"))
        assertEquals("single", event.getJSONObject("data").getString("type"))
        assertEquals("2026-12-16T18:00:01Z", event.getString("at"))
    }

    @Test
    fun `a press with no time counts from when it arrived, and anything else is no press`() {
        val event = TabletDiscovery.buttonEvent("""{"device_name":"Whisper Quiet Btn","type":"hold"}""", "2026-12-16T18:00:09Z")!!
        assertEquals("2026-12-16T18:00:09Z", event.getString("at"))
        assertNull(TabletDiscovery.buttonEvent("not json", "2026-12-16T18:00:09Z"))
        assertNull(TabletDiscovery.buttonEvent("""{"type":"single"}""", "2026-12-16T18:00:09Z"))
    }
}
