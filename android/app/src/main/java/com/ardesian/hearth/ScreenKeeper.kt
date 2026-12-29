package com.ardesian.hearth

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings

// Keeps a tablet that's always meant to be on, on (BuildConfig.ALWAYS_ON).
//
// The window's keep-screen-on flag only holds off Android's own timeout, and only while the app is
// in front. The power button, a cover's magnet, the maker's battery saver, or the moment an update
// takes the app away all still turn the screen off, and nothing on a wall turns it back on. So this
// hears the screen go off and turns it on again, with the app in front of whatever was there.
//
// `onWentOff` is told what the tablet was doing, for the site's error log: nobody is there to see.
class ScreenKeeper(
    private val activity: Activity,
    private val wasInFront: () -> Boolean,
    private val onWentOff: (String) -> Unit,
) {
    private val power = activity.getSystemService(Context.POWER_SERVICE) as PowerManager
    private val limit = WakeLimit()

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = screenWentOff()
    }

    fun start() {
        activity.setShowWhenLocked(true)
        activity.setTurnScreenOn(true)
        neverTimeOut()
        activity.registerReceiver(receiver, IntentFilter(Intent.ACTION_SCREEN_OFF))
    }

    fun stop() = activity.unregisterReceiver(receiver)

    // Setup writes this too. Android's settings, or a maker's, can put a short one back.
    private fun neverTimeOut() {
        if (!Settings.System.canWrite(activity)) return
        Settings.System.putInt(activity.contentResolver, Settings.System.SCREEN_OFF_TIMEOUT, Int.MAX_VALUE)
    }

    private fun screenWentOff() {
        val battery = battery()
        val charging = battery.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
        val level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        onWentOff(describe(level, charging))
        if (limit.allows(SystemClock.elapsedRealtime(), level, charging)) turnOn()
    }

    // Two ways, since Android 14 lets the lock wake the screen only with a permission setup grants
    // over USB. Opening the app wakes it by itself, once the screen has finished going off.
    @Suppress("DEPRECATION")
    private fun turnOn() {
        neverTimeOut()
        power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "hearth:reopen").acquire(REOPEN_MS * 2)
        activity.window.decorView.postDelayed({
            try {
                val flags = PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP
                power.newWakeLock(flags, "hearth:screen").acquire(REOPEN_MS)
            } catch (_: SecurityException) {}
            val open = Intent(activity, MainActivity::class.java)
            activity.applicationContext.startActivity(open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }, SETTLE_MS)
    }

    private fun describe(level: Int, charging: Boolean): String {
        val timeout = Settings.System.getInt(activity.contentResolver, Settings.System.SCREEN_OFF_TIMEOUT, -1)
        return listOf(
            "Screen went off",
            if (wasInFront()) "app in front" else "app not in front",
            if (charging) "charging at $level%" else "on battery at $level%",
            if (power.isPowerSaveMode) "battery saver on" else "battery saver off",
            if (timeout == Int.MAX_VALUE) "no timeout" else "timeout ${timeout / 1000}s",
        ).joinToString(", ")
    }

    private fun battery(): Intent =
        activity.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: Intent()

    companion object {
        private const val SETTLE_MS = 1_000L
        private const val REOPEN_MS = 5_000L
    }
}

// Whether the screen comes back on. A closed cover turns it straight off again, so a run of tries is
// given up on until some time has passed; and a battery about to run flat is left alone.
class WakeLimit {
    private val tries = ArrayDeque<Long>()

    fun allows(now: Long, level: Int, charging: Boolean): Boolean {
        if (!charging && level in 0..LOW_BATTERY) return false
        while (tries.isNotEmpty() && now - tries.first() > WINDOW_MS) tries.removeFirst()
        if (tries.size >= MOST_TRIES) return false
        tries.addLast(now)
        return true
    }

    companion object {
        const val LOW_BATTERY = 10
        const val MOST_TRIES = 5
        const val WINDOW_MS = 10 * 60_000L
    }
}
