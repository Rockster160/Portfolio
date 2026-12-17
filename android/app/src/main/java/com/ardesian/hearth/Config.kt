package com.ardesian.hearth

import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import org.json.JSONObject
import java.io.File

// What `bin/tablet setup` told this tablet: which page it shows, the one-time
// sign-in link, how to reach Home Assistant, and the MQTT login it announces
// itself to Home Assistant with. Kept in the app's private storage; the token
// and the MQTT password never leave it and are never logged.
class Config(context: Context) {
    private val prefs: SharedPreferences =
        context.getSharedPreferences("hearth_config", Context.MODE_PRIVATE)
    private val setupFile: File? = context.getExternalFilesDir(null)?.let { File(it, SETUP_FILE) }

    val startUrl: String
        get() = prefs.getString("start_url", null) ?: BuildConfig.DEFAULT_START_URL

    // Everything the offline copy keeps, and every request the app makes for
    // the page, is limited to this.
    val origin: String
        get() = originOf(startUrl)

    val deviceName: String
        get() = prefs.getString("device_name", null) ?: android.os.Build.MODEL

    val hassUrl: String?
        get() = prefs.getString("hass_url", null)?.trimEnd('/')

    val hassToken: String?
        get() = prefs.getString("hass_token", null)

    val hassConfigured: Boolean
        get() = !hassUrl.isNullOrBlank() && !hassToken.isNullOrBlank()

    // 0-255, the system brightness the tablet runs at; null leaves it alone.
    val brightness: Int?
        get() = prefs.getInt("brightness", -1).takeIf { it >= 0 }

    val mqttHost: String?
        get() = prefs.getString("mqtt_host", null)

    val mqttPort: Int
        get() = prefs.getString("mqtt_port", null)?.toIntOrNull() ?: 1883

    val mqttUser: String?
        get() = prefs.getString("mqtt_user", null)

    val mqttPassword: String?
        get() = prefs.getString("mqtt_password", null)

    val mqttConfigured: Boolean
        get() = !mqttHost.isNullOrBlank()

    // This tablet in Home Assistant: made once and kept, so renaming the tablet
    // renames its device there rather than making a second one.
    val tabletId: String
        get() = prefs.getString("tablet_id", null) ?: java.util.UUID.randomUUID().toString().take(8).also {
            prefs.edit().putString("tablet_id", it).commit()
        }

    // 0-255. Set by setup, and by Home Assistant through the Brightness number.
    fun saveBrightness(level: Int) {
        prefs.edit().putInt("brightness", level.coerceIn(0, 255)).apply()
    }

    // Opened once, on the first start after setup, and then forgotten: the link
    // only works once anyway.
    fun takeSignInUrl(): String? {
        val url = prefs.getString("sign_in_url", null) ?: return null
        prefs.edit().remove("sign_in_url").commit()
        return url
    }

    // Reads setup.json from the folder `adb push` can reach, keeps what it says
    // here, and deletes it, so the token sits in shared storage only for the
    // moment between the push and the next start. True when there was one.
    fun importSetup(): Boolean {
        val file = setupFile ?: return false
        if (!file.exists()) return false
        val json = try {
            JSONObject(file.readText())
        } catch (_: Exception) {
            file.delete()
            return false
        }
        val edit = prefs.edit()
        val keys = listOf(
            "start_url", "sign_in_url", "hass_url", "hass_token", "device_name",
            "mqtt_host", "mqtt_port", "mqtt_user", "mqtt_password",
        )
        for (key in keys) {
            val value = json.optString(key, "")
            if (value.isNotBlank()) edit.putString(key, value.trim())
        }
        if (json.has("brightness")) edit.putInt("brightness", json.optInt("brightness", -1))
        edit.commit()
        file.delete()
        return true
    }

    companion object {
        const val SETUP_FILE = "setup.json"

        fun originOf(url: String): String {
            val uri = Uri.parse(url)
            val port = if (uri.port > 0) ":${uri.port}" else ""
            return "${uri.scheme}://${uri.host}$port"
        }
    }
}
