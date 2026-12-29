package com.ardesian.hearth

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import android.util.Log
import android.webkit.CookieManager
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

// Why the app last stopped when nobody asked it to, sent to the site's error
// log (/client_errors, the same place a page's own errors go) once it's
// running again. A Java crash writes its stack trace to a file on the way down
// (HearthApplication); Android's own record of each exit covers what no
// handler sees: a native crash, a frozen app, a kill for memory.
//
// Sent on every page load until the server takes it, so a crash during a
// deploy, when the server is down, goes out with the first page after it.
class ExitReports(private val context: Context) {
    private val prefs = context.getSharedPreferences("exit_reports", Context.MODE_PRIVATE)
    private val client = OkHttpClient.Builder().callTimeout(20, TimeUnit.SECONDS).build()
    private val worker = Executors.newSingleThreadExecutor()
    private val sending = AtomicBoolean(false)

    fun send(origin: String, userAgent: String, page: String) {
        if (!sending.compareAndSet(false, true)) return
        worker.execute {
            try {
                pending().forEach { report ->
                    if (!post(origin, userAgent, page, report)) return@execute
                    report.done()
                }
            } catch (e: Throwable) {
                Log.w(TAG, "couldn't send exit reports: $e")
            } finally {
                sending.set(false)
            }
        }
    }

    // What the tablet was doing when its screen went off (ScreenKeeper). One a day is enough to say
    // why, and a power button somebody likes to press isn't a failure each time.
    fun noteScreenOff(note: String) {
        val now = System.currentTimeMillis()
        if (now - prefs.getLong(SCREEN_OFF_AT, 0L) < DAY_MS) return
        prefs.edit().putString(SCREEN_OFF, note).putLong(SCREEN_OFF_AT, now).apply()
    }

    private class Report(val name: String, val message: String, val stack: String, val done: () -> Unit)

    private fun pending(): List<Report> {
        val reports = mutableListOf<Report>()
        val crash = crashFile(context)
        val crashedAt = if (crash.exists()) crash.lastModified() else null
        if (crashedAt != null) {
            val text = crash.readText()
            val first = text.lineSequence().firstOrNull().orEmpty()
            reports += Report("HearthAppCrashed", first.ifBlank { "crashed" }, text) { crash.delete() }
        }
        prefs.getString(SCREEN_OFF, null)?.let { note ->
            reports += Report("ScreenWentOff", note, "") { prefs.edit().remove(SCREEN_OFF).apply() }
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return reports
        val sentUntil = prefs.getLong(SENT_UNTIL, 0L)
        val activity = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        activity.getHistoricalProcessExitReasons(context.packageName, 0, 10)
            .filter { it.timestamp > sentUntil && it.reason in UNASKED }
            .filterNot { it.reason == ApplicationExitInfo.REASON_CRASH && crashedAt != null && Math.abs(it.timestamp - crashedAt) < SAME_CRASH_MS }
            .sortedBy { it.timestamp }
            .forEach { exit ->
                reports += Report("HearthAppStopped", describe(exit), trace(exit)) {
                    prefs.edit().putLong(SENT_UNTIL, exit.timestamp).apply()
                }
            }
        return reports
    }

    // "Low memory (using 412 MB): <Android's description>"
    private fun describe(exit: ApplicationExitInfo): String {
        val reason = when (exit.reason) {
            ApplicationExitInfo.REASON_CRASH -> "Crash"
            ApplicationExitInfo.REASON_CRASH_NATIVE -> "Native crash"
            ApplicationExitInfo.REASON_ANR -> "Not responding"
            ApplicationExitInfo.REASON_LOW_MEMORY -> "Low memory"
            ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "Excessive resource use"
            ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "Failed to start"
            ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "A process it depends on died"
            else -> "Stopped (reason ${exit.reason})"
        }
        val memory = if (exit.pss > 0) " (using ${exit.pss / 1024} MB)" else ""
        // A Java crash's description is just "crash"; its trace is in the
        // crash file, or was never kept (a crash before this reporting).
        val detail = exit.description?.takeUnless { it.isBlank() || it.equals("crash", ignoreCase = true) }
        return if (detail == null) "$reason$memory" else "$reason$memory: $detail"
    }

    // A frozen app's thread dump is text; a native crash's record is binary,
    // so only its description goes.
    private fun trace(exit: ApplicationExitInfo): String {
        if (exit.reason != ApplicationExitInfo.REASON_ANR) return ""
        return try {
            exit.traceInputStream?.bufferedReader()?.use { it.readText().take(TRACE_CHARS) }.orEmpty()
        } catch (_: Exception) {
            ""
        }
    }

    private fun post(origin: String, userAgent: String, page: String, report: Report): Boolean {
        val url = "$origin/client_errors"
        val body = JSONObject()
            .put("kind", "app")
            .put("name", report.name)
            .put("message", report.message)
            .put("stack", report.stack)
            .put("page", page)
            .put("build", BuildConfig.VERSION_NAME)
            .toString()
        val request = Request.Builder()
            .url(url)
            .header("User-Agent", userAgent)
            .apply { CookieManager.getInstance().getCookie(url)?.let { header("Cookie", it) } }
            .post(body.toRequestBody("application/json".toMediaType()))
            .build()
        return try {
            client.newCall(request).execute().use { it.isSuccessful }
        } catch (_: Exception) {
            false
        }
    }

    companion object {
        private const val TAG = "HearthExit"
        private const val SENT_UNTIL = "sent_until"
        private const val SCREEN_OFF = "screen_off"
        private const val SCREEN_OFF_AT = "screen_off_at"
        private const val DAY_MS = 24 * 60 * 60_000L
        private const val TRACE_CHARS = 4000

        // A crash Android recorded this close to the crash file is the same one,
        // and the file has its trace.
        private const val SAME_CRASH_MS = 10_000L

        private val UNASKED = setOf(
            ApplicationExitInfo.REASON_CRASH,
            ApplicationExitInfo.REASON_CRASH_NATIVE,
            ApplicationExitInfo.REASON_ANR,
            ApplicationExitInfo.REASON_LOW_MEMORY,
            ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE,
            ApplicationExitInfo.REASON_INITIALIZATION_FAILURE,
            ApplicationExitInfo.REASON_DEPENDENCY_DIED,
        )

        fun crashFile(context: Context) = File(context.filesDir, "last_crash.txt")
    }
}
