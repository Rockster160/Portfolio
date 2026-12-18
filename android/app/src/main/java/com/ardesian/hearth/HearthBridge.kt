package com.ardesian.hearth

import android.webkit.JavascriptInterface
import org.json.JSONArray
import org.json.JSONObject

// `window.HearthApp` in the page: the native side of
// app/javascript/src/support/hearth_app.js. Every argument and answer is a
// String (JSON as text, booleans as "true"/"false"); news goes the other way
// as `hearth:<name>` window events (MainActivity#emit).
//
// Methods run on the web view's own background thread, so anything that
// touches a view is posted to the main thread.
class HearthBridge(private val activity: MainActivity) {

    @JavascriptInterface
    fun info(): String = JSONObject()
        .put("app_version", BuildConfig.VERSION_NAME)
        .put("version_code", BuildConfig.VERSION_CODE)
        .put("device_name", activity.config.deviceName)
        .put("start_url", activity.config.startUrl)
        .put("hass", activity.config.hassConfigured)
        .put("app", BuildConfig.FLAVOR)
        .toString()

    @JavascriptInterface
    fun storeGet(key: String): String? = activity.store.get(key)

    // Returns once the value is on disk.
    @JavascriptInterface
    fun storePut(key: String, value: String): String {
        activity.store.put(key, value)
        return "ok"
    }

    @JavascriptInterface
    fun storeDelete(key: String): String {
        activity.store.delete(key)
        return "ok"
    }

    @JavascriptInterface
    fun clock(): String = activity.clock.stamp().toString()

    @JavascriptInterface
    fun hassCall(domain: String, service: String, data: String?): String? {
        val payload = try {
            JSONObject(data ?: "{}")
        } catch (_: Exception) {
            JSONObject()
        }
        return activity.hass.callService(domain, service, payload)
    }

    @JavascriptInterface
    fun hassWatch(json: String?): String {
        val watch = try {
            JSONObject(json ?: "{}")
        } catch (_: Exception) {
            JSONObject()
        }
        activity.hass.watch(strings(watch.optJSONArray("entities")), strings(watch.optJSONArray("events")))
        return "ok"
    }

    @JavascriptInterface
    fun hassStates(): String = activity.hass.knownStates().toString()

    @JavascriptInterface
    fun hassConnected(): String = activity.hass.connected.toString()

    @JavascriptInterface
    fun softOff(on: String?): String {
        activity.runOnUiThread { activity.setSoftOff(on == "true") }
        return "ok"
    }

    @JavascriptInterface
    fun setIdle(idle: String?): String {
        activity.runOnUiThread { activity.setIdle(idle == "true") }
        return "ok"
    }

    @JavascriptInterface
    fun checkForUpdate(): String {
        activity.updater.check()
        return "ok"
    }

    @JavascriptInterface
    fun openPanel(): String {
        activity.runOnUiThread { activity.showPanel() }
        return "ok"
    }

    private fun strings(array: JSONArray?): List<String> =
        (0 until (array?.length() ?: 0)).mapNotNull { array?.optString(it)?.takeIf(String::isNotBlank) }
}
