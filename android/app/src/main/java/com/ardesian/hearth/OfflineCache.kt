package com.ardesian.hearth

import android.util.Log
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

// The app's own offline copy of its pages, so a tablet switched on with no
// internet opens the last complete version every time, whatever state the
// browser's caches are in. Pages inside the app don't register service workers
// (support/hearth_app.js), so this is the only offline layer.
//
// It answers the web view's GETs to the site (see OfflineRoutes for which):
//   * a page: the network within SHELL_WAIT_S, kept once every asset it names
//     is kept; the kept copy when the network fails or errors; else a page
//     that keeps trying
//   * an asset: the kept copy, else the network, kept
//   * JSON: the network, kept; the kept answer for a failure, a 5xx, or a
//     network slower than DATA_WAIT_S
// Cookies are carried both ways through the web view's CookieManager, so the
// app's requests are signed in exactly as the page is.
class OfflineCache(private val dir: File, private val origin: () -> String, private val userAgent: () -> String) {
    private val pages = File(dir, "pages").apply { mkdirs() }
    private val assets = File(dir, "assets").apply { mkdirs() }
    private val data = File(dir, "data").apply { mkdirs() }
    private val background = Executors.newSingleThreadExecutor()

    private val client = OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .build()

    fun intercept(request: WebResourceRequest): WebResourceResponse? {
        val url = request.url.toString()
        val accept = request.requestHeaders["Accept"] ?: request.requestHeaders["accept"]
        return when (OfflineRoutes.route(request.method, url, origin(), accept, request.isForMainFrame)) {
            Route.SHELL -> shell(url, request.requestHeaders)
            Route.ASSET -> asset(url, request.requestHeaders)
            Route.DATA -> data(url, request.requestHeaders)
            Route.PASS -> null
        }
    }

    private fun shell(url: String, headers: Map<String, String>): WebResourceResponse? {
        val key = OfflineRoutes.shellKey(url)
        val kept = read(pages, key)
        val response = fetch(OfflineRoutes.withoutReloadParam(url), headers, SHELL_WAIT_S)
        response?.use { res ->
            // The web view follows a redirect (to sign in, say) itself.
            if (res.isRedirect) return null
            val body = res.body?.bytes() ?: ByteArray(0)
            val type = res.header("Content-Type") ?: "text/html; charset=utf-8"
            val html = String(body, Charsets.UTF_8)
            if (res.code == 200 && OfflineRoutes.isShell(html)) {
                background.execute { keepShell(key, url, html, type) }
                return respond(res.code, type, body)
            }
            // A 404 or a refusal is the real answer; a 5xx isn't, so the kept
            // copy stands in for it.
            if (res.code < 500) return respond(res.code, type, body)
        }
        if (kept != null) return respond(200, kept.type, kept.body)
        return respond(503, "text/html; charset=utf-8", UNREACHABLE_HTML.toByteArray())
    }

    private fun asset(url: String, headers: Map<String, String>): WebResourceResponse? {
        val key = url
        read(assets, key)?.let { return respond(200, it.type, it.body) }
        val response = fetch(url, headers, ASSET_WAIT_S) ?: return null
        response.use { res ->
            if (res.code != 200) return null
            val body = res.body?.bytes() ?: return null
            val type = res.header("Content-Type") ?: guessType(url)
            write(assets, key, type, body)
            return respond(200, type, body)
        }
    }

    private fun data(url: String, headers: Map<String, String>): WebResourceResponse? {
        val kept = read(data, url)
        val response = fetch(url, headers, if (kept != null) DATA_WAIT_S else ASSET_WAIT_S)
        response?.use { res ->
            val body = res.body?.bytes() ?: ByteArray(0)
            val type = res.header("Content-Type") ?: "application/json"
            if (res.isSuccessful) {
                write(data, url, type, body)
                return respond(res.code, type, body)
            }
            if (res.code < 500 || kept == null) return respond(res.code, type, body)
        }
        if (kept != null) return respond(200, kept.type, kept.body)
        return respond(503, "application/json", "{\"error\":\"offline\"}".toByteArray())
    }

    // Kept only once every asset it names is kept, so a kept page never opens
    // to a script that isn't there. A page whose assets don't all arrive leaves
    // the copy before it where it was.
    private fun keepShell(key: String, url: String, html: String, type: String) {
        try {
            val needed = OfflineRoutes.assetUrls(html, url, origin())
            val complete = needed.all { asset -> read(assets, asset) != null || fetchAsset(asset) }
            if (!complete) {
                Log.w(TAG, "kept page $key unchanged: an asset didn't arrive")
                return
            }
            write(pages, key, type, html.toByteArray())
            prune()
        } catch (e: Exception) {
            Log.w(TAG, "couldn't keep $key: ${e.message}")
        }
    }

    // A few tries a moment apart: a slow tablet drops the odd request.
    private fun fetchAsset(url: String): Boolean {
        repeat(ASSET_TRIES) { attempt ->
            fetch(url, emptyMap(), ASSET_WAIT_S)?.use { res ->
                if (res.code == 200) {
                    val body = res.body?.bytes() ?: return@use
                    write(assets, url, res.header("Content-Type") ?: guessType(url), body)
                    return true
                }
                if (res.code < 500) return false
            }
            if (attempt < ASSET_TRIES - 1) Thread.sleep(ASSET_RETRY_MS)
        }
        return false
    }

    private fun prune() {
        val named = mutableSetOf<String>()
        pages.listFiles { f -> f.name.endsWith(".meta") }?.forEach { meta ->
            val entry = readFile(meta) ?: return@forEach
            named += OfflineRoutes.assetUrls(String(entry.body), origin() + entry.key, origin())
        }
        assets.listFiles { f -> f.name.endsWith(".meta") }?.forEach { meta ->
            val key = JSONObject(meta.readText()).optString("key")
            if (OfflineRoutes.isBundle(key) && key !in named) {
                meta.delete()
                File(assets, meta.nameWithoutExtension + ".body").delete()
            }
        }
    }

    private fun fetch(url: String, headers: Map<String, String>, waitSeconds: Long): Response? {
        val builder = Request.Builder().url(url).get()
        headers.forEach { (name, value) ->
            if (!name.equals("Cookie", ignoreCase = true)) builder.header(name, value)
        }
        builder.header("User-Agent", userAgent())
        CookieManager.getInstance().getCookie(url)?.let { builder.header("Cookie", it) }
        val call = client.newCall(builder.build())
        call.timeout().timeout(waitSeconds, TimeUnit.SECONDS)
        return try {
            call.execute().also { res ->
                val cookies = CookieManager.getInstance()
                res.headers("Set-Cookie").forEach { cookies.setCookie(url, it) }
                if (res.headers("Set-Cookie").isNotEmpty()) cookies.flush()
            }
        } catch (e: Exception) {
            null
        }
    }

    private class Entry(val key: String, val type: String, val body: ByteArray)

    private fun name(key: String): String =
        MessageDigest.getInstance("SHA-256").digest(key.toByteArray()).joinToString("") { "%02x".format(it) }

    // Body first, then the meta that makes it count, each through a temp file
    // and a rename, so a power cut mid-write leaves the old entry or none.
    private fun write(folder: File, key: String, type: String, body: ByteArray) {
        val base = name(key)
        atomicWrite(File(folder, "$base.body"), body)
        atomicWrite(File(folder, "$base.meta"), JSONObject().put("key", key).put("type", type).toString().toByteArray())
    }

    private fun atomicWrite(target: File, bytes: ByteArray) {
        val temp = File(target.parentFile, target.name + ".tmp")
        temp.outputStream().use { out ->
            out.write(bytes)
            out.fd.sync()
        }
        temp.renameTo(target)
    }

    private fun read(folder: File, key: String): Entry? = readFile(File(folder, name(key) + ".meta"))

    private fun readFile(meta: File): Entry? {
        if (!meta.exists()) return null
        val body = File(meta.parentFile, meta.nameWithoutExtension + ".body")
        if (!body.exists()) return null
        return try {
            val info = JSONObject(meta.readText())
            Entry(info.optString("key"), info.optString("type"), body.readBytes())
        } catch (_: Exception) {
            null
        }
    }

    private fun respond(code: Int, contentType: String, body: ByteArray): WebResourceResponse {
        val mime = contentType.substringBefore(";").trim().ifEmpty { "application/octet-stream" }
        val charset = Regex("charset=([^;]+)").find(contentType)?.groupValues?.get(1)?.trim()
        return WebResourceResponse(mime, charset, code, reason(code), mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(body))
    }

    private fun reason(code: Int) = when (code) {
        200 -> "OK"
        404 -> "Not Found"
        503 -> "Service Unavailable"
        else -> "Status $code"
    }

    private fun guessType(url: String): String = when {
        url.endsWith(".js") -> "application/javascript"
        url.endsWith(".css") -> "text/css"
        url.endsWith(".png") -> "image/png"
        url.endsWith(".svg") -> "image/svg+xml"
        url.endsWith(".webp") -> "image/webp"
        url.endsWith(".woff2") -> "font/woff2"
        url.endsWith(".mp3") -> "audio/mpeg"
        url.endsWith(".webmanifest") -> "application/manifest+json"
        else -> "application/octet-stream"
    }

    companion object {
        private const val TAG = "HearthOffline"
        const val SHELL_WAIT_S = 10L
        const val DATA_WAIT_S = 5L
        const val ASSET_WAIT_S = 30L
        const val ASSET_TRIES = 3
        const val ASSET_RETRY_MS = 1500L

        // Nothing kept and no server: a page that says so and keeps trying.
        val UNREACHABLE_HTML = """
            <!doctype html>
            <html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>Reconnecting</title>
            <style>
              body { margin: 0; min-height: 100vh; display: grid; place-items: center;
                background: #0B1220; color: #94A3B8; font: 16px system-ui, sans-serif; }
            </style></head>
            <body><p>Can't reach the server. Trying again…</p>
            <script>setInterval(() => location.reload(), 5000);</script></body></html>
        """.trimIndent()
    }
}
