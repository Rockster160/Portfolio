package com.ardesian.hearth

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

// Installing an update stops the running app; this brings it straight back.
class UpdatedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val launch = Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(launch)
    }
}
