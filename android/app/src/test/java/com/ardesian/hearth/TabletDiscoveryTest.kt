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
    fun `battery is one state, with charging riding along on it`() {
        val battery = components.getJSONObject("battery")
        assertEquals("sensor", battery.getString("platform"))
        assertEquals("battery", battery.getString("device_class"))
        assertEquals("{{ value_json.battery }}", battery.getString("value_template"))
        assertEquals(false, components.has("charging"))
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
}
