package com.ardesian.hearth

import android.os.Handler
import android.os.Looper
import android.util.Log
import org.eclipse.paho.client.mqttv3.IMqttActionListener
import org.eclipse.paho.client.mqttv3.IMqttDeliveryToken
import org.eclipse.paho.client.mqttv3.IMqttToken
import org.eclipse.paho.client.mqttv3.MqttAsyncClient
import org.eclipse.paho.client.mqttv3.MqttCallbackExtended
import org.eclipse.paho.client.mqttv3.MqttConnectOptions
import org.eclipse.paho.client.mqttv3.MqttMessage
import org.eclipse.paho.client.mqttv3.persist.MemoryPersistence
import org.json.JSONObject
import java.time.Instant

// The tablet as a device in Home Assistant, over the Pi's MQTT broker (see
// TabletDiscovery for what it announces).
//
// Its readings are one retained JSON object, published again whenever one of
// them changes. A retained "offline" last will makes the broker mark the tablet
// unavailable the moment its connection drops, which the charger automation
// counts on. Commands from Home Assistant, and every wall button's press
// (TabletDiscovery.BUTTON_TOPIC), arrive on the main thread.
class TabletDevice(
    private val config: Config,
    private val onCommand: (name: String, payload: String) -> Unit,
    private val onButton: (event: JSONObject) -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())
    private val readings = JSONObject()
    private var client: MqttAsyncClient? = null
    private var stopped = true
    private var publishQueued = false
    private var retryMs = RETRY_FIRST_MS

    fun start() {
        if (!config.mqttConfigured || !stopped) return
        stopped = false
        val id = config.tabletId
        val mqtt = try {
            MqttAsyncClient("tcp://${config.mqttHost}:${config.mqttPort}", "familiar_tablet_$id", MemoryPersistence())
        } catch (e: Exception) {
            Log.w(TAG, "MQTT broker address refused: ${e.message}")
            return
        }
        mqtt.setCallback(object : MqttCallbackExtended {
            // Every connection, the first and each automatic reconnect: the
            // session is clean, so the subscriptions are made again with it.
            override fun connectComplete(reconnect: Boolean, serverURI: String) = announce(mqtt, id)

            override fun connectionLost(cause: Throwable?) {
                Log.w(TAG, "MQTT connection lost: ${cause?.message}")
            }

            override fun messageArrived(topic: String, message: MqttMessage) {
                val payload = String(message.payload, Charsets.UTF_8)
                if (topic == TabletDiscovery.BUTTON_TOPIC) {
                    // A retained press would be an old one replayed on connect.
                    if (message.isRetained) return
                    val event = TabletDiscovery.buttonEvent(payload, Instant.now().toString()) ?: return
                    main.post { onButton(event) }
                    return
                }
                val name = TabletDiscovery.commandOf(id, topic) ?: return
                main.post { onCommand(name, payload) }
            }

            override fun deliveryComplete(token: IMqttDeliveryToken?) {}
        })
        client = mqtt
        connect(mqtt, id)
    }

    fun stop() {
        stopped = true
        val mqtt = client ?: return
        client = null
        try {
            if (mqtt.isConnected) {
                mqtt.publish(TabletDiscovery.availabilityTopic(config.tabletId), OFFLINE, 1, true)
                mqtt.disconnect()
            }
            mqtt.close(true)
        } catch (_: Exception) {}
    }

    // Merges readings in and publishes the object once, a moment later, however
    // many arrive together. Unchanged readings publish nothing.
    fun report(vararg changes: Pair<String, Any?>) {
        synchronized(readings) {
            val changed = changes.filter { (key, value) -> readings.opt(key)?.toString() != value?.toString() }
            if (changed.isEmpty()) return
            changed.forEach { (key, value) -> readings.put(key, value ?: JSONObject.NULL) }
            if (publishQueued) return
            publishQueued = true
        }
        main.postDelayed(::publishReadings, 250)
    }

    // The first connection is retried here with a growing wait; once one has
    // succeeded, Paho reconnects by itself.
    private fun connect(mqtt: MqttAsyncClient, id: String) {
        val options = MqttConnectOptions().apply {
            isAutomaticReconnect = true
            isCleanSession = true
            keepAliveInterval = 30
            connectionTimeout = 10
            maxReconnectDelay = 60
            config.mqttUser?.takeIf(String::isNotBlank)?.let { userName = it }
            config.mqttPassword?.takeIf(String::isNotBlank)?.let { password = it.toCharArray() }
            setWill(TabletDiscovery.availabilityTopic(id), OFFLINE, 1, true)
        }
        try {
            mqtt.connect(options, null, object : IMqttActionListener {
                override fun onSuccess(token: IMqttToken?) {
                    retryMs = RETRY_FIRST_MS
                }

                override fun onFailure(token: IMqttToken?, error: Throwable?) {
                    Log.w(TAG, "MQTT connect failed: ${error?.message}")
                    val wait = retryMs
                    retryMs = (retryMs * 2).coerceAtMost(RETRY_MAX_MS)
                    main.postDelayed({ if (!stopped && !mqtt.isConnected) connect(mqtt, id) }, wait)
                }
            })
        } catch (e: Exception) {
            Log.w(TAG, "MQTT connect refused: ${e.message}")
        }
    }

    private fun announce(mqtt: MqttAsyncClient, id: String) {
        try {
            val discovery = TabletDiscovery.config(id, config.deviceName, BuildConfig.VERSION_NAME)
            mqtt.publish(TabletDiscovery.configTopic(id), discovery.toString().toByteArray(), 1, true)
            mqtt.publish(TabletDiscovery.availabilityTopic(id), ONLINE, 1, true)
            mqtt.subscribe(TabletDiscovery.commandTopic(id, "+"), 1)
            mqtt.subscribe(TabletDiscovery.BUTTON_TOPIC, 0)
        } catch (e: Exception) {
            Log.w(TAG, "MQTT announce failed: ${e.message}")
        }
        publishReadings()
    }

    private fun publishReadings() {
        val body = synchronized(readings) {
            publishQueued = false
            readings.toString()
        }
        val mqtt = client ?: return
        if (!mqtt.isConnected) return
        try {
            mqtt.publish(TabletDiscovery.stateTopic(config.tabletId), body.toByteArray(), 1, true)
        } catch (e: Exception) {
            Log.w(TAG, "MQTT publish failed: ${e.message}")
        }
    }

    companion object {
        private const val TAG = "HearthDevice"
        private const val RETRY_FIRST_MS = 2_000L
        private const val RETRY_MAX_MS = 60_000L
        private val ONLINE = "online".toByteArray()
        private val OFFLINE = "offline".toByteArray()
    }
}
