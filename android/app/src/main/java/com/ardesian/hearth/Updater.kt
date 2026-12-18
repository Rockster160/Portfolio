package com.ardesian.hearth

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.provider.Settings
import android.util.Log
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

// Keeps the app current with no one at the tablet. The site publishes
// /hearth_app/version.json (Calendar's, /calendar_app/version.json) beside the
// app file (`bin/tablet release`); a higher
// version_code than this build's is downloaded, checked against its sha256 and
// installed through PackageInstaller.
//
// It installs only while the screen is idle (the page reports that, see
// support/hearth_app.js#setIdle), so an update never lands mid-cook. Android 12+
// lets an app update itself without a tap once it's been allowed to install
// apps, which `bin/tablet setup` grants.
class Updater(private val context: Context, private val origin: () -> String) {
    private val client = OkHttpClient.Builder().readTimeout(60, TimeUnit.SECONDS).build()
    private val worker = Executors.newSingleThreadExecutor()
    private val downloaded = File(context.cacheDir, "update.apk")

    @Volatile private var ready: Int? = null
    @Volatile var idle: Boolean = false
        set(value) {
            field = value
            if (value) installIfReady()
        }

    fun check() {
        worker.execute {
            try {
                val versionUrl = origin() + BuildConfig.UPDATE_PATH + "/version.json"
                val info = client.newCall(Request.Builder().url(versionUrl).build()).execute().use { res ->
                    if (!res.isSuccessful) return@execute
                    JSONObject(res.body?.string().orEmpty())
                }
                val code = info.optInt("version_code")
                if (code <= BuildConfig.VERSION_CODE || code == ready) {
                    installIfReady()
                    return@execute
                }
                val sha = info.optString("sha256")
                val url = resolve(info.optString("url"))
                client.newCall(Request.Builder().url(url).build()).execute().use { res ->
                    if (!res.isSuccessful) return@execute
                    res.body?.byteStream()?.use { input ->
                        downloaded.outputStream().use { out -> input.copyTo(out) }
                    }
                }
                if (sha.isBlank() || sha256(downloaded) != sha.lowercase()) {
                    Log.w(TAG, "update $code didn't match its checksum; not installing")
                    downloaded.delete()
                    return@execute
                }
                ready = code
                installIfReady()
            } catch (e: Exception) {
                Log.w(TAG, "update check failed: ${e.message}")
            }
        }
    }

    // Installing stops the app, and Android lets it open itself again only
    // with the "display over other apps" permission (bin/tablet setup grants
    // it). Without that, an update would leave the tablet on Android's own
    // home screen, so it waits for the next setup instead.
    private fun installIfReady() {
        if (!idle || ready == null || !downloaded.exists()) return
        if (!Settings.canDrawOverlays(context)) {
            Log.w(TAG, "update $ready waits: the app couldn't reopen itself after it")
            return
        }
        worker.execute { install() }
    }

    private fun install() {
        if (ready == null) return
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            session.openWrite("hearth.apk", 0, downloaded.length()).use { out ->
                downloaded.inputStream().use { it.copyTo(out) }
                session.fsync(out)
            }
            val intent = Intent(context, InstallResultReceiver::class.java)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            val pending = PendingIntent.getBroadcast(context, sessionId, intent, flags)
            ready = null
            session.commit(pending.intentSender)
        }
    }

    private fun resolve(url: String): String =
        if (url.startsWith("http")) url else origin() + (if (url.startsWith("/")) url else "/$url")

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    companion object {
        private const val TAG = "HearthUpdate"
    }
}
