package com.ardesian.hearth

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OfflineRoutesTest {
    private val origin = "https://ardesian.com"

    private fun route(url: String, accept: String? = null, mainFrame: Boolean = false, method: String = "GET") =
        OfflineRoutes.route(method, url, origin, accept, mainFrame)

    @Test
    fun `the pages a tablet can open offline are kept whole`() {
        listOf("/", "/kiosk", "/kitchen", "/calendar", "/calendar?date=2026-12-21", "/calendar/month?month=2027-01", "/hearth/61", "/lists", "/lists/5", "/hearth/61?_bust=k1")
            .forEach { assertEquals(it, Route.SHELL, route(origin + it, mainFrame = true)) }
    }

    @Test
    fun `the hearth index and other pages are left to the network`() {
        assertEquals(Route.PASS, route("$origin/hearth", mainFrame = true))
        assertEquals(Route.PASS, route("$origin/hearth/61/manifest.webmanifest", mainFrame = true))
        assertEquals(Route.PASS, route("$origin/recipes", mainFrame = true))
    }

    @Test
    fun `a page fetched by script is not a page load`() {
        assertEquals(Route.PASS, route("$origin/hearth/61"))
    }

    @Test
    fun `assets and kept data`() {
        assertEquals(Route.ASSET, route("$origin/assets/application-abc.js"))
        assertEquals(Route.ASSET, route("$origin/byte_favicon/byte.png"))
        assertEquals(Route.DATA, route("$origin/familiar/timers?hearth_id=61", accept = "application/json"))
    }

    @Test
    fun `posts and other sites are never touched`() {
        assertEquals(Route.PASS, route("$origin/familiar/timers", accept = "application/json", method = "POST"))
        assertEquals(Route.PASS, route("http://192.168.1.5:8123/api/states", accept = "application/json"))
        assertEquals(Route.PASS, route("https://evil.example/assets/x.js"))
    }

    @Test
    fun `the reload's buster names the same page`() {
        assertEquals("/hearth/61", OfflineRoutes.shellKey("$origin/hearth/61?_bust=k1"))
        assertEquals("$origin/hearth/61", OfflineRoutes.withoutReloadParam("$origin/hearth/61?_bust=k1"))
        assertEquals("$origin/?conversation_id=12", OfflineRoutes.withoutReloadParam("$origin/?_bust=k1&conversation_id=12"))
    }

    @Test
    fun `a page is kept only when it's really one of ours`() {
        assertTrue(OfflineRoutes.isShell("<meta name=\"familiar-shell\" content=\"ok\">"))
        assertTrue(OfflineRoutes.isShell("<meta name=\"lists-shell\" content=\"ok\">"))
        assertTrue(OfflineRoutes.isShell("<meta name=\"calendar-shell\" content=\"ok\">"))
        assertFalse(OfflineRoutes.isShell("<h1>502 Bad Gateway</h1>"))
    }

    @Test
    fun `only same-origin assets a page names count, and only bundles are pruned`() {
        val html = """<script src="/assets/application-v2.js"></script>
            <link href="https://cdn.example/x.css"><img src="/assets/face.png"><a href="/recipes">"""
        assertEquals(
            setOf("$origin/assets/application-v2.js", "$origin/assets/face.png"),
            OfflineRoutes.assetUrls(html, "$origin/hearth/61", origin),
        )
        assertTrue(OfflineRoutes.isBundle("$origin/assets/application-v2.js"))
        assertFalse(OfflineRoutes.isBundle("$origin/assets/face.png"))
    }
}
