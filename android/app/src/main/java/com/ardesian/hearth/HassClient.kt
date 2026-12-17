package com.ardesian.hearth

import android.os.Handler
import android.util.Log
import android.os.Looper
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

// Home Assistant on the home network, straight from the tablet: no trip
// through the site, so the lights still answer with the internet down.
//
// One WebSocket, authenticated with the long-lived token from setup. It hears
// every state change and passes on the ones the page is watching; it calls
// services for the page. A dropped connection reconnects with a growing wait.
//
// State changes are the only events it subscribes to, so the token can be a
// non-admin user's: Home Assistant lets only an admin subscribe to any other
// event. Wall button presses come over MQTT instead (TabletDevice).
//
// The tablet as a device in Home Assistant is TabletDevice, over MQTT.
class HassClient(
    private val config: Config,
    private val emit: (event: String, detail: JSONObject) -> Unit,
) {
    private val client = OkHttpClient.Builder()
        .pingInterval(30, TimeUnit.SECONDS)
        .connectTimeout(10, TimeUnit.SECONDS)
        .build()
    private val main = Handler(Looper.getMainLooper())
    private val nextId = AtomicInteger(1)

    private var socket: WebSocket? = null
    private var authenticated = false
    private var stopped = true
    private var backoffMs = BACKOFF_FIRST_MS

    // Message id -> the call id the page was given, for call_service results.
    private val pendingCalls = ConcurrentHashMap<Int, String>()
    private var subscribed = false

    @Volatile private var watchedEntities: Set<String> = emptySet()
    @Volatile private var watchedEvents: Set<String> = emptySet()
    private val states = ConcurrentHashMap<String, JSONObject>()

    val connected: Boolean
        get() = authenticated

    fun start() {
        if (!config.hassConfigured) return
        stopped = false
        connect()
    }

    fun stop() {
        stopped = true
        socket?.close(1000, "stopped")
        socket = null
        authenticated = false
    }

    fun watch(entities: Collection<String>, events: Collection<String>) {
        watchedEntities = entities.toSet()
        watchedEvents = events.toSet()
        if (authenticated) {
            subscribeEvents()
            fetchStates()
        }
    }

    fun knownStates(): JSONObject {
        val out = JSONObject()
        states.forEach { (id, state) -> if (id in watchedEntities) out.put(id, state) }
        return out
    }

    // Answers the id the outcome will carry, or null with no connection to
    // call through.
    fun callService(domain: String, service: String, data: JSONObject): String? {
        val ws = socket
        if (!authenticated || ws == null) return null
        val id = nextId.getAndIncrement()
        val callId = "hass-$id"
        pendingCalls[id] = callId
        val message = JSONObject()
            .put("id", id)
            .put("type", "call_service")
            .put("domain", domain)
            .put("service", service)
            .put("service_data", data)
        ws.send(message.toString())
        return callId
    }

    private fun connect() {
        val base = config.hassUrl ?: return
        val wsUrl = base.replaceFirst("http", "ws") + "/api/websocket"
        val request = Request.Builder().url(wsUrl).build()
        socket = client.newWebSocket(request, Listener())
    }

    private fun scheduleReconnect() {
        if (stopped) return
        val wait = backoffMs
        backoffMs = (backoffMs * 2).coerceAtMost(BACKOFF_MAX_MS)
        main.postDelayed({ if (!stopped && !authenticated) connect() }, wait)
    }

    private inner class Listener : WebSocketListener() {
        override fun onMessage(webSocket: WebSocket, text: String) {
            val message = try {
                JSONObject(text)
            } catch (_: Exception) {
                return
            }
            when (message.optString("type")) {
                "auth_required" -> webSocket.send(
                    JSONObject().put("type", "auth").put("access_token", config.hassToken).toString(),
                )
                "auth_ok" -> {
                    authenticated = true
                    backoffMs = BACKOFF_FIRST_MS
                    subscribed = false
                    subscribeEvents()
                    fetchStates()
                    emit("hass-connection", JSONObject().put("connected", true))
                }
                "auth_invalid" -> {
                    Log.w(TAG, "Home Assistant refused the token")
                    stopped = true
                    webSocket.close(1000, "auth invalid")
                }
                "event" -> onEvent(message.optJSONObject("event") ?: return)
                "result" -> onResult(message)
            }
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) = dropped()

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = dropped()
    }

    private fun dropped() {
        val was = authenticated
        authenticated = false
        socket = null
        if (was) emit("hass-connection", JSONObject().put("connected", false))
        pendingCalls.values.forEach { callId ->
            emit("hass-result", JSONObject().put("id", callId).put("ok", false).put("error", "disconnected"))
        }
        pendingCalls.clear()
        scheduleReconnect()
    }

    private fun subscribeEvents() {
        val ws = socket ?: return
        if (subscribed) return
        ws.send(
            JSONObject()
                .put("id", nextId.getAndIncrement())
                .put("type", "subscribe_events")
                .put("event_type", "state_changed")
                .toString(),
        )
        subscribed = true
    }

    private val statesRequestId = AtomicInteger(0)

    private fun fetchStates() {
        val ws = socket ?: return
        val id = nextId.getAndIncrement()
        statesRequestId.set(id)
        ws.send(JSONObject().put("id", id).put("type", "get_states").toString())
    }

    private fun onResult(message: JSONObject) {
        val id = message.optInt("id")
        if (id == statesRequestId.get()) {
            val list = message.optJSONArray("result") ?: return
            for (i in 0 until list.length()) {
                val state = list.optJSONObject(i) ?: continue
                val entityId = state.optString("entity_id")
                if (entityId !in watchedEntities) continue
                val detail = stateDetail(entityId, state, state.optJSONObject("context")?.optString("id"))
                states[entityId] = detail
                emit("hass-state", detail)
            }
            return
        }
        val callId = pendingCalls.remove(id) ?: return
        val detail = JSONObject().put("id", callId).put("ok", message.optBoolean("success"))
        message.optJSONObject("error")?.let { detail.put("error", it.optString("message")) }
        emit("hass-result", detail)
    }

    private fun onEvent(event: JSONObject) {
        val type = event.optString("event_type")
        val data = event.optJSONObject("data") ?: JSONObject()
        val contextId = event.optJSONObject("context")?.optString("id")
        if (type == "state_changed") {
            val entityId = data.optString("entity_id")
            if (entityId !in watchedEntities) return
            val newState = data.optJSONObject("new_state") ?: return
            val detail = stateDetail(entityId, newState, contextId)
            states[entityId] = detail
            emit("hass-state", detail)
            if ("state_changed" !in watchedEvents) return
        }
        if (type !in watchedEvents) return
        emit(
            "hass-event",
            JSONObject()
                .put("event_type", type)
                .put("data", data)
                .put("context_id", contextId)
                .put("at", event.optString("time_fired")),
        )
    }

    private fun stateDetail(entityId: String, state: JSONObject, contextId: String?) = JSONObject()
        .put("entity_id", entityId)
        .put("state", state.optString("state"))
        .put("attributes", state.optJSONObject("attributes") ?: JSONObject())
        .put("context_id", contextId ?: state.optJSONObject("context")?.optString("id"))
        .put("at", state.optString("last_changed"))

    companion object {
        private const val TAG = "HearthHass"
        private const val BACKOFF_FIRST_MS = 2_000L
        private const val BACKOFF_MAX_MS = 60_000L
    }
}
