package com.ardesian.hearth

import android.content.Context
import android.os.SystemClock
import android.provider.Settings
import org.json.JSONObject
import java.io.File
import java.time.Instant

// When something happened, as well as this tablet can tell. A tablet whose
// battery ran flat can boot with its clock in the past and no internet to put
// it right, so every stamp says whether the clock could be believed, and
// carries how long the tablet had been on, which no clock change moves. The
// server corrects an untrusted stamp from those (see support/hearth_app.js).
class DeviceClock(private val context: Context, private val store: DurableStore) {

    fun stamp(): JSONObject {
        val now = System.currentTimeMillis()
        val latest = store.get(LATEST_KEY)?.toLongOrNull() ?: 0L
        val trusted = ClockTrust.trusted(now, latest)
        if (trusted && now > latest) store.put(LATEST_KEY, now.toString())
        return JSONObject()
            .put("at", Instant.ofEpochMilli(now).toString())
            .put("elapsed_ms", SystemClock.elapsedRealtime())
            .put("boot_id", bootId())
            .put("trusted", trusted)
    }

    private fun bootId(): String {
        val fromKernel = try {
            File("/proc/sys/kernel/random/boot_id").readText().trim()
        } catch (_: Exception) {
            ""
        }
        if (fromKernel.isNotEmpty()) return fromKernel
        val count = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, 0)
        return "boot-$count"
    }

    companion object {
        private const val LATEST_KEY = "clock.latest_trusted_ms"
    }
}

object ClockTrust {
    // Network time nudges a clock back by a few seconds now and then; that's not
    // a clock reset, so a minute's slack.
    const val SLACK_MS = 60_000L

    // A clock reading earlier than the latest time this tablet has ever
    // believed has been reset. Nothing seen yet: there's nothing to doubt.
    fun trusted(nowMs: Long, latestTrustedMs: Long): Boolean =
        latestTrustedMs <= 0L || nowMs >= latestTrustedMs - SLACK_MS
}
