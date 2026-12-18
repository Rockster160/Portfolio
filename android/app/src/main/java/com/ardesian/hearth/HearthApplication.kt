package com.ardesian.hearth

import android.app.AlarmManager
import android.app.Application
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.util.Log

// A crash on a wall tablet would otherwise leave whatever Android shows next
// until someone noticed. The app is the home screen, so Android reopens it when
// home is next needed; the alarm here brings it back sooner where Android
// allows a background start (bin/tablet setup grants it). The trace is kept
// for ExitReports to send once the app is back.
class HearthApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            Log.e("Hearth", "crashed; relaunching", error)
            try {
                ExitReports.crashFile(this).writeText(Log.getStackTraceString(error))
            } catch (_: Throwable) {}
            relaunchSoon(this)
            previous?.uncaughtException(thread, error)
        }
    }

    companion object {
        fun relaunchSoon(context: Context) {
            val intent = Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            val pending = PendingIntent.getActivity(
                context,
                0,
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val alarms = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            alarms.set(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + 2_000, pending)
        }
    }
}
