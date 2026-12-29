package com.ardesian.hearth

import android.annotation.SuppressLint
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.ColorStateList
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.media.AudioManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.animation.AccelerateInterpolator
import android.view.animation.DecelerateInterpolator
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import org.json.JSONObject
import java.io.File

// The whole app: one full-screen web view showing the page this tablet was set
// up for. Android's bars are hidden; a swipe in from the left edge opens a small
// panel (Reload, Android Settings, Exit). The screen stays on while it shows.
//
// Hearth is also a device in Home Assistant (TabletDevice): it reports its
// battery, screen, whether someone's using it, volume, brightness, page and
// Wi-Fi, and answers the commands Home Assistant sends. Agenda is never given
// a Home Assistant, so that side of it stays off.
class MainActivity : Activity() {
    lateinit var config: Config
    lateinit var store: DurableStore
    lateinit var clock: DeviceClock
    lateinit var hass: HassClient
    lateinit var updater: Updater
    lateinit var device: TabletDevice
    private lateinit var offline: OfflineCache
    private lateinit var exits: ExitReports
    private lateinit var audio: AudioManager

    private lateinit var root: FrameLayout
    private var webView: WebView? = null
    private var screenKeeper: ScreenKeeper? = null
    private var leftFrontAt: Long? = 0L
    private var panel: View? = null
    private val receivers = mutableListOf<BroadcastReceiver>()
    private var brightnessObserver: ContentObserver? = null
    private var cover: View? = null
    private var banner: View? = null
    private var softOff = false
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private val toSpeak = mutableListOf<String>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        config = Config(this)
        config.importSetup()
        store = DurableStore(this)
        clock = DeviceClock(this, store)
        hass = HassClient(config, ::emit)
        updater = Updater(this) { config.origin }
        device = TabletDevice(config, ::onDeviceCommand) { press -> emit("hass-event", press) }
        audio = getSystemService(AUDIO_SERVICE) as AudioManager
        offline = OfflineCache(File(filesDir, "offline"), { config.origin }, { userAgent() })
        exits = ExitReports(this)

        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (BuildConfig.ALWAYS_ON) {
            screenKeeper = ScreenKeeper(this, ::wasInFront) { exits.noteScreenOff(it) }.also { it.start() }
        }
        hideSystemBars()
        applyBrightness()

        root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        setContentView(root)
        buildWebView()
        addEdgeSwipe()

        val signIn = config.takeSignInUrl()
        webView?.loadUrl(signIn ?: config.startUrl)

        hass.start()
        device.report("screen" to "ON", "in_use" to "ON", "volume" to volume(), "brightness" to brightnessPercent())
        device.start()
        watchBattery()
        watchVolume()
        watchBrightness()
        watchWifi()
        updater.check()
    }

    override fun onStop() {
        super.onStop()
        leftFrontAt = SystemClock.elapsedRealtime()
    }

    // Whether the app was showing as the screen went off, which stops it a moment before it's told.
    private fun wasInFront(): Boolean {
        val left = leftFrontAt ?: return true
        return SystemClock.elapsedRealtime() - left < 3_000
    }

    override fun onResume() {
        super.onResume()
        leftFrontAt = null
        // The page that sends reports may not load again for days.
        exits.send(config.origin, userAgent(), Uri.parse(webView?.url ?: config.startUrl).path ?: "/")
        hideSystemBars()
        // A setup pushed while the app was running takes effect on the next
        // return to it (bin/tablet setup relaunches it for this).
        if (config.importSetup()) {
            hass.stop()
            hass.start()
            device.stop()
            device.start()
            applyBrightness()
            device.report("brightness" to brightnessPercent())
            webView?.loadUrl(config.takeSignInUrl() ?: config.startUrl)
        }
        emit("resume", JSONObject())
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemBars()
    }

    override fun onDestroy() {
        receivers.forEach { unregisterReceiver(it) }
        screenKeeper?.stop()
        brightnessObserver?.let { contentResolver.unregisterContentObserver(it) }
        hass.stop()
        device.stop()
        tts?.shutdown()
        super.onDestroy()
    }

    // Back stays inside the page: the wall shows one page, and backing out of
    // the home screen would land on nothing.
    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        val view = webView ?: return
        if (panel != null) hidePanel() else if (view.canGoBack()) view.goBack()
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun buildWebView() {
        val view = WebView(this)
        view.setBackgroundColor(Color.BLACK)
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            mediaPlaybackRequiresUserGesture = false
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
            textZoom = 100
            cacheMode = WebSettings.LOAD_DEFAULT
            userAgentString = userAgent(defaultUa = userAgentString)
        }
        CookieManager.getInstance().setAcceptCookie(true)
        view.addJavascriptInterface(HearthBridge(this), "HearthApp")
        view.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
                offline.intercept(request)

            // A crashed or killed renderer takes the web view with it. A new
            // one, on the same page, rather than a blank screen.
            // A soft-off the page asked for is the page's to end, and a page
            // that's reloading or leaving can't: it comes back thinking it's
            // awake, under a backlight held at its lowest that no tap or
            // brightness change gets past. One Home Assistant asked for has
            // the app's own cover and stays.
            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
                if (softOff && cover == null) setSoftOff(false)
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                rebuildWebView()
                return true
            }

            override fun onPageFinished(view: WebView, url: String) {
                CookieManager.getInstance().flush()
                val page = Uri.parse(url).path ?: url
                device.report("page" to page)
                exits.send(config.origin, userAgent(), page)
            }
        }
        root.addView(view, 0, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        webView = view
    }

    private fun rebuildWebView() {
        val old = webView
        val url = old?.url ?: config.startUrl
        webView = null
        old?.let {
            root.removeView(it)
            it.destroy()
        }
        buildWebView()
        webView?.loadUrl(url)
    }

    private var baseUserAgent: String? = null

    private fun userAgent(defaultUa: String? = null): String {
        if (defaultUa != null) baseUserAgent = defaultUa.substringBefore(" ArcanaHearth/")
        return "${baseUserAgent ?: "Android"} ${BuildConfig.AGENT_NAME}/${BuildConfig.VERSION_NAME}"
    }

    // News for the page, as a `hearth:<name>` window event.
    fun emit(name: String, detail: JSONObject) {
        val script = "window.dispatchEvent(new CustomEvent(${JSONObject.quote("hearth:$name")}, { detail: $detail }));"
        runOnUiThread { webView?.evaluateJavascript(script, null) }
    }

    private fun hideSystemBars() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.hide(WindowInsetsCompat.Type.systemBars())
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
    }

    // The tablet's own brightness, from setup, when the app may write system
    // settings (bin/tablet setup grants it).
    private fun applyBrightness() {
        val level = config.brightness ?: return
        if (!Settings.System.canWrite(this)) return
        Settings.System.putInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS_MODE, Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL)
        Settings.System.putInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS, level.coerceIn(0, 255))
    }

    // Soft-off is privacy, not power saving: the backlight goes to its lowest
    // behind a black cover, and nothing sleeps. A page that blanks itself (the
    // Kitchen) draws its own cover and says so here; Home Assistant turning the
    // Screen off gets this one, over any page, and the page hears about it.
    // A tap on either wakes it.
    fun setSoftOff(on: Boolean, fromPage: Boolean = true) {
        if (!on) hideCover()
        if (on == softOff) return
        softOff = on
        val attributes = window.attributes
        attributes.screenBrightness = if (on) 0.0f else WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        window.attributes = attributes
        if (on && !fromPage) showCover()
        if (!fromPage) emit("screen", JSONObject().put("on", !on))
        device.report("screen" to if (on) "OFF" else "ON")
    }

    // The page has been left alone long enough (or just touched).
    fun setIdle(idle: Boolean) {
        updater.idle = idle
        device.report("in_use" to if (idle) "OFF" else "ON")
    }

    private fun showCover() {
        if (cover != null) return
        val view = View(this).apply {
            setBackgroundColor(Color.BLACK)
            setOnClickListener { setSoftOff(false, fromPage = false) }
        }
        root.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        cover = view
    }

    private fun hideCover() {
        cover?.let { root.removeView(it) }
        cover = null
    }

    // ---- Home Assistant's commands (TabletDevice) ----

    private fun onDeviceCommand(name: String, payload: String) {
        when (name) {
            "screen" -> setSoftOff(!payload.trim().equals("ON", ignoreCase = true), fromPage = false)
            "volume" -> payload.trim().toFloatOrNull()?.let { setVolume(it.toInt()) }
            "brightness" -> payload.trim().toFloatOrNull()?.let { setBrightnessPercent(it.toInt()) }
            "reload" -> webView?.reload()
            "restart" -> restartApp()
            "message" -> {
                setSoftOff(false, fromPage = false)
                showBanner(payload)
            }
            "speak" -> speak(payload)
        }
        emit("command", JSONObject().put("name", name).put("payload", payload))
    }

    // A push from Home Assistant, across the top of whatever page is showing
    // until it's tapped or a minute has passed. A newer one replaces it.
    private fun showBanner(text: String) {
        val message = text.trim()
        if (message.isEmpty()) return
        hideBanner()
        val density = resources.displayMetrics.density
        val view = TextView(this).apply {
            this.text = message
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 30f)
            gravity = Gravity.CENTER
            setBackgroundColor(Color.argb(235, 15, 23, 42))
            val pad = (24 * density).toInt()
            setPadding(pad, pad, pad, pad)
            setOnClickListener { hideBanner() }
        }
        root.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP))
        banner = view
        root.postDelayed({ if (banner === view) hideBanner() }, 60_000)
    }

    private fun hideBanner() {
        banner?.let { root.removeView(it) }
        banner = null
    }

    private fun speak(text: String) {
        val words = text.trim()
        if (words.isEmpty()) return
        val engine = tts
        if (engine != null && ttsReady) {
            engine.speak(words, TextToSpeech.QUEUE_ADD, null, words.hashCode().toString())
            return
        }
        toSpeak += words
        if (engine != null) return
        tts = TextToSpeech(this) { status ->
            ttsReady = status == TextToSpeech.SUCCESS
            if (ttsReady) toSpeak.forEach { tts?.speak(it, TextToSpeech.QUEUE_ADD, null, it.hashCode().toString()) }
            toSpeak.clear()
        }
    }

    // Comes back by itself through the crash handler's relaunch alarm.
    private fun restartApp() {
        HearthApplication.relaunchSoon(this)
        finishAndRemoveTask()
        Process.killProcess(Process.myPid())
    }

    // Media volume, which is what the pages' sounds play on, as 0-100.
    private fun volume(): Int {
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        return audio.getStreamVolume(AudioManager.STREAM_MUSIC) * 100 / max
    }

    private fun setVolume(percent: Int) {
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        audio.setStreamVolume(AudioManager.STREAM_MUSIC, (percent.coerceIn(0, 100) * max + 50) / 100, 0)
        device.report("volume" to volume())
    }

    private fun brightnessPercent(): Int? = config.brightness?.let { (it * 100 + 127) / 255 }

    private fun setBrightnessPercent(percent: Int) {
        config.saveBrightness((percent.coerceIn(0, 100) * 255 + 50) / 100)
        applyBrightness()
        device.report("brightness" to brightnessPercent())
    }

    private fun listen(action: String, onReceive: (Intent) -> Unit) {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) = onReceive(intent)
        }
        registerReceiver(receiver, IntentFilter(action))
        receivers += receiver
    }

    private fun watchBattery() {
        var last: Pair<Int, Boolean>? = null
        // Fires for temperature and voltage too, so only a change in level or
        // charging goes anywhere.
        listen(Intent.ACTION_BATTERY_CHANGED) { intent ->
            val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
            if (level < 0 || scale <= 0) return@listen
            val now = level * 100 / scale to (intent.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0)
            if (now == last) return@listen
            last = now
            emit("battery", JSONObject().put("level", now.first).put("charging", now.second))
            device.report("battery" to now.first, "charging" to now.second)
        }
    }

    // Android's volume keys and anything else that moves it.
    // The slider on the tablet itself is kept as its brightness, so the next
    // start of the app (an update, a restart) doesn't put the old level back.
    private fun watchBrightness() {
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                val level = Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS, -1)
                if (level < 0 || level == config.brightness) return
                config.saveBrightness(level)
                device.report("brightness" to brightnessPercent())
            }
        }
        contentResolver.registerContentObserver(Settings.System.getUriFor(Settings.System.SCREEN_BRIGHTNESS), false, observer)
        brightnessObserver = observer
    }

    private fun watchVolume() {
        listen("android.media.VOLUME_CHANGED_ACTION") { device.report("volume" to volume()) }
    }

    // Rounded to 5 dBm, so ordinary flicker doesn't republish every reading.
    @Suppress("DEPRECATION")
    private fun watchWifi() {
        val wifi = applicationContext.getSystemService(WIFI_SERVICE) as WifiManager
        fun rounded(rssi: Int) = if (rssi <= -127) null else (rssi / 5) * 5
        device.report("wifi" to rounded(wifi.connectionInfo.rssi))
        listen(WifiManager.RSSI_CHANGED_ACTION) { intent ->
            device.report("wifi" to rounded(intent.getIntExtra(WifiManager.EXTRA_NEW_RSSI, -127)))
        }
    }

    // ---- the edge panel ----

    @SuppressLint("ClickableViewAccessibility")
    private fun addEdgeSwipe() {
        val density = resources.displayMetrics.density
        val strip = View(this)
        var startX = 0f
        strip.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> startX = event.rawX
                MotionEvent.ACTION_MOVE -> if (event.rawX - startX > 60 * density) showPanel()
            }
            true
        }
        root.addView(strip, FrameLayout.LayoutParams((18 * density).toInt(), ViewGroup.LayoutParams.MATCH_PARENT, Gravity.START))
    }

    // A sheet that slides in from the edge it was swiped from. A tap outside it, Back, or 15
    // seconds untouched closes it.
    fun showPanel() {
        if (panel != null) return
        val density = resources.displayMetrics.density
        fun dp(value: Int) = (value * density).toInt()
        val corner = 28 * density

        val sheet = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                setColor(PANEL_SURFACE)
                cornerRadii = floatArrayOf(0f, 0f, corner, corner, corner, corner, 0f, 0f)
            }
            elevation = dp(16).toFloat()
            setPadding(dp(16), dp(36), dp(16), dp(24))
            // Taps between the rows stay on the sheet rather than reaching the scrim behind it.
            isClickable = true
        }
        sheet.addView(TextView(this).apply {
            text = getString(R.string.app_name)
            setTextColor(PANEL_TEXT)
            textSize = 26f
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setPadding(dp(14), 0, dp(14), 0)
        })
        sheet.addView(TextView(this).apply {
            text = "Version ${BuildConfig.VERSION_NAME}"
            setTextColor(PANEL_MUTED)
            textSize = 15f
            setPadding(dp(14), dp(4), dp(14), dp(28))
        })

        fun row(icon: Int, label: String, action: () -> Unit) = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), 0, dp(14), 0)
            val shape = GradientDrawable().apply {
                setColor(Color.WHITE)
                cornerRadius = 16 * density
            }
            background = RippleDrawable(ColorStateList.valueOf(PANEL_PRESSED), null, shape)
            addView(ImageView(context).apply {
                setImageResource(icon)
                imageTintList = ColorStateList.valueOf(PANEL_MUTED)
            }, LinearLayout.LayoutParams(dp(26), dp(26)))
            addView(TextView(context).apply {
                text = label
                setTextColor(PANEL_TEXT)
                textSize = 20f
                setPadding(dp(20), 0, 0, 0)
            })
            setOnClickListener {
                hidePanel()
                action()
            }
            sheet.addView(this, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(64)))
        }
        row(R.drawable.panel_reload, "Reload") { webView?.reload() }
        row(R.drawable.panel_settings, "Android Settings") {
            startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        // Leaving the app sits apart at the bottom, away from the everyday rows.
        sheet.addView(View(this), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        sheet.addView(View(this).apply { setBackgroundColor(PANEL_DIVIDER) },
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1)).apply {
                setMargins(dp(14), 0, dp(14), dp(12))
            })
        row(R.drawable.panel_exit, "Exit") { exitToOtherLauncher() }

        val width = dp(320)
        val scrim = FrameLayout(this).apply {
            setBackgroundColor(Color.argb(140, 0, 0, 0))
            alpha = 0f
            setOnClickListener { hidePanel() }
            addView(sheet, FrameLayout.LayoutParams(width, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.START))
        }
        root.addView(scrim, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        panel = scrim
        sheet.translationX = -width.toFloat()
        scrim.animate().alpha(1f).setDuration(PANEL_ANIMATION_MS).start()
        sheet.animate().translationX(0f).setDuration(PANEL_ANIMATION_MS + 60)
            .setInterpolator(DecelerateInterpolator(2f)).start()
        root.removeCallbacks(autoHidePanel)
        root.postDelayed(autoHidePanel, 15_000)
    }

    private val autoHidePanel = Runnable { hidePanel() }

    private fun hidePanel() {
        val scrim = panel as? ViewGroup ?: return
        panel = null
        root.removeCallbacks(autoHidePanel)
        val sheet = scrim.getChildAt(0)
        sheet.animate().translationX(-sheet.width.toFloat()).setDuration(PANEL_ANIMATION_MS)
            .setInterpolator(AccelerateInterpolator()).start()
        scrim.animate().alpha(0f).setDuration(PANEL_ANIMATION_MS)
            .withEndAction { root.removeView(scrim) }.start()
    }

    // This app is the home screen, so Home brings it straight back. Exit opens
    // another launcher (the tablet's own), or Android's home-app picker when
    // there isn't one.
    private fun exitToOtherLauncher() {
        val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        val others = packageManager.queryIntentActivities(home, 0).filter { it.activityInfo.packageName != packageName }
        val target = others.firstOrNull()
        if (target != null) {
            val intent = Intent(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_HOME)
                .setClassName(target.activityInfo.packageName, target.activityInfo.name)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
        } else {
            startActivity(Intent(Settings.ACTION_HOME_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }
}

// The edge panel's colors: a dark sheet that reads the same over a light or dark page.
private val PANEL_SURFACE = Color.rgb(17, 24, 39)
private val PANEL_TEXT = Color.rgb(241, 245, 249)
private val PANEL_MUTED = Color.rgb(148, 163, 184)
private val PANEL_PRESSED = Color.argb(48, 255, 255, 255)
private val PANEL_DIVIDER = Color.argb(28, 255, 255, 255)
private const val PANEL_ANIMATION_MS = 180L
