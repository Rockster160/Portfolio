package com.ardesian.hearth

import java.net.URI

// Which of the offline copy's rules a request falls under. Pure, so the JVM
// tests can say which branch any request takes.
enum class Route {
    // A page the tablet can open offline: kept whole, with its assets.
    SHELL,

    // A built asset: digested, so a kept one never goes stale.
    ASSET,

    // JSON a page asks for: the network's answer, kept for when there isn't one.
    DATA,

    // Everything else goes to the network untouched.
    PASS,
}

object OfflineRoutes {
    // The reload's cache-buster (familiar/index.js#hardReload). It names the
    // same page, so it's kept under the bare address.
    const val RELOAD_PARAM = "_bust"

    private val SHELL_PATH = Regex("^/(kiosk|kitchen|calendar|calendar/month|lists|lists/\\d+|hearth/\\d+)?$")
    private val ASSET_PATH = Regex("^/(assets|byte_favicon)/")
    private val SHELL_MARKERS = listOf(
        "<meta name=\"familiar-shell\" content=\"ok\">",
        "<meta name=\"lists-shell\" content=\"ok\">",
        "<meta name=\"calendar-shell\" content=\"ok\">",
    )
    private val ASSET_REF = Regex("""\b(?:src|href)=["']([^"']+)["']""")

    fun route(method: String, url: String, origin: String, accept: String?, mainFrame: Boolean): Route {
        if (!method.equals("GET", ignoreCase = true)) return Route.PASS
        val uri = parse(url) ?: return Route.PASS
        if (originOf(uri) != origin) return Route.PASS

        val path = uri.rawPath.orEmpty().ifEmpty { "/" }
        if (ASSET_PATH.containsMatchIn(path)) return Route.ASSET
        if (mainFrame && SHELL_PATH.matches(path)) return Route.SHELL
        if (accept?.contains("application/json") == true) return Route.DATA
        return Route.PASS
    }

    // The key a shell is kept under: its path. The chat's `conversation_id`
    // and the reload's buster both name the same page.
    fun shellKey(url: String): String = parse(url)?.rawPath.orEmpty().ifEmpty { "/" }

    // The address to fetch, without the buster, which only exists to get past
    // caches this copy replaces.
    fun withoutReloadParam(url: String): String {
        val uri = parse(url) ?: return url
        val query = uri.rawQuery ?: return url
        val kept = query.split("&").filterNot { it == RELOAD_PARAM || it.startsWith("$RELOAD_PARAM=") }
        val base = url.substringBefore("?")
        return if (kept.isEmpty()) base else "$base?${kept.joinToString("&")}"
    }

    fun isShell(html: String): Boolean = SHELL_MARKERS.any { html.contains(it) }

    // Every same-origin asset a page's markup names, as absolute URLs.
    fun assetUrls(html: String, pageUrl: String, origin: String): Set<String> {
        val base = parse(pageUrl) ?: return emptySet()
        return ASSET_REF.findAll(html).mapNotNull { match ->
            val resolved = try {
                base.resolve(match.groupValues[1])
            } catch (_: Exception) {
                null
            } ?: return@mapNotNull null
            if (originOf(resolved) != origin) return@mapNotNull null
            if (!ASSET_PATH.containsMatchIn(resolved.rawPath.orEmpty())) return@mapNotNull null
            resolved.toString()
        }.toSet()
    }

    // A bundle (JS or CSS) is digested per build, so one no kept page names
    // will never be asked for again. Images and fonts are loaded by styles and
    // scripts, which a page's markup doesn't list, so they're never pruned.
    fun isBundle(url: String): Boolean {
        val path = parse(url)?.rawPath.orEmpty()
        return path.startsWith("/assets/") && (path.endsWith(".js") || path.endsWith(".css"))
    }

    fun originOf(uri: URI): String {
        val port = if (uri.port > 0) ":${uri.port}" else ""
        return "${uri.scheme}://${uri.host}$port"
    }

    private fun parse(url: String): URI? = try {
        URI(url)
    } catch (_: Exception) {
        null
    }
}
