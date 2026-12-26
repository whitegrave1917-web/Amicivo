package com.cuplivo.cuplivo

import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.*
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.*
import android.view.*
import android.widget.ImageView
import android.widget.Toast
import androidx.core.app.NotificationCompat
import kotlin.math.*
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/** A projection session with a detached output surface between taps. */
class BorzoiService : Service() {
    companion object {
        // Use Flutter's selected language only for the pet, never the entire process.
        fun localized(base: android.content.Context, language: String?): android.content.Context {
            if (language.isNullOrBlank()) return base
            val config = android.content.res.Configuration()
            config.setLocale(java.util.Locale.forLanguageTag(language))
            return base.createConfigurationContext(config)
        }

        // Short local samples use the media stream, independent of call ringer mode.
        fun importBark(context: android.content.Context): Boolean = runCatching {
            val staged = java.io.File(context.filesDir, "borzoi-bark.pending")
            require(staged.length() in 1L..(5L * 1024 * 1024))
            val probe = android.media.MediaPlayer()
            try {
                probe.setDataSource(staged.absolutePath)
                probe.prepare()
                require(probe.duration in 1..6000 && probe.trackInfo.any {
                    it.trackType == android.media.MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO
                })
            } finally {
                probe.release()
            }
            staged.renameTo(java.io.File(context.filesDir, "borzoi-bark.audio"))
        }.getOrDefault(false)

        fun playBark(context: android.content.Context, variation: Float = 1f,
                     bark: String? = null): android.media.MediaPlayer? {
            val audio = context.getSystemService(AUDIO_SERVICE) as android.media.AudioManager
            if (audio.getStreamVolume(android.media.AudioManager.STREAM_MUSIC) == 0) {
                Toast.makeText(context, R.string.pet_volume, Toast.LENGTH_SHORT).show()
                return null
            }
            if (audio.ringerMode != android.media.AudioManager.RINGER_MODE_NORMAL) {
                Toast.makeText(context, R.string.pet_silent, Toast.LENGTH_SHORT).show()
                return null
            }
            val player = android.media.MediaPlayer()
            fun report() {
                player.release()
                Toast.makeText(context, R.string.pet_audio_error, Toast.LENGTH_SHORT).show()
            }
            try {
                player.setAudioAttributes(android.media.AudioAttributes.Builder()
                    .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
                if (bark == "custom") {
                    player.setDataSource(java.io.File(context.filesDir, "borzoi-bark.audio").absolutePath)
                } else {
                    val source = if (bark == "pixel") context.assets.openFd("borzoi_pixel.wav")
                        else context.resources.openRawResourceFd(R.raw.borzoi_ruff)
                    source.use { player.setDataSource(it.fileDescriptor, it.startOffset, it.length) }
                }
                player.setOnPreparedListener {
                    runCatching {
                        it.playbackParams = android.media.PlaybackParams()
                            .setSpeed(variation).setPitch(variation)
                    }
                    it.start()
                }
                player.setOnCompletionListener { it.release() }
                player.setOnErrorListener { _, _, _ -> report(); true }
                player.prepareAsync()
                return player
            } catch (_: Exception) {
                report()
                return null
            }
        }

        var channel: MethodChannel? = null
        var react: ((String, String, Int, Boolean, String?, String, Int) -> Unit)? = null
    }
    private val encoder = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var petContext: android.content.Context = this
    private val wm by lazy { getSystemService(WINDOW_SERVICE) as WindowManager }
    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var reader: ImageReader? = null
    private var pet: ImageView? = null
    private val motion = BorzoiMotion(this, main)
    private val tricks = listOf("idle-yawn", "idle-scratch", "idle-stretch", "idle-chase")
    private var lastTrick = ""
    private var lastTouch = 0L
    private var touching = false
    private var pendingTap = false
    private val singleTap = Runnable {
        if (pendingTap && !touching && !busy && pet != null) capture()
        pendingTap = false
    }

    private fun animateOnce(name: String, next: () -> Unit = ::idleMotion) {
        val dog = pet ?: return
        if (!motion.play(dog, name, next)) next()
    }

    private val leisure = object : Runnable {
        override fun run() {
            val dog = pet ?: return
            if (motion.active == "idle" && !busy && panel == null && !touching && !pendingTap && bubble == null) {
                if (SystemClock.uptimeMillis() - lastTouch >= 120_000L) {
                    animateOnce("sleep-enter") {
                        if (!motion.play(dog, "sleep-loop")) idleMotion()
                    }
                    return
                }
                lastTrick = tricks.filterNot { it == lastTrick }.random()
                animateOnce(lastTrick)
            }
            scheduleLeisure()
        }
    }

    private fun scheduleLeisure() {
        main.removeCallbacks(leisure)
        val remaining = 120_000L - (SystemClock.uptimeMillis() - lastTouch)
        val delay = if (remaining > 0) minOf(remaining, (16L..32L).random() * 1000) else 5000L
        main.postDelayed(leisure, delay)
    }

    private fun interacted() {
        lastTouch = SystemClock.uptimeMillis()
        scheduleLeisure()
    }
    private val replyWaitTimeout = Runnable {
        if (motion.active == "wait") idleMotion()
    }

    private fun idleMotion() {
        main.removeCallbacks(replyWaitTimeout)
        val dog = pet ?: return
        if (!motion.play(dog, "idle")) {
            motion.stop()
            dog.setImageBitmap(portrait())
        }
    }

    private fun waitMotion() {
        val dog = pet ?: return
        main.removeCallbacks(replyWaitTimeout)
        if (motion.play(dog, "wait")) main.postDelayed(replyWaitTimeout, 90_000)
        else idleMotion()
    }
    private var preview: View? = null
    private var busy = false
    private var sessionId: String? = null
    private var callback: MediaProjection.Callback? = null
    private var aspect = 0.0
    private fun dp(n: Int) = (n * resources.displayMetrics.density).roundToInt()
    override fun onBind(intent: Intent?) = null

    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val grant = intent?.getParcelableExtra<Intent>("grant")
        if (grant == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (projection != null) {
            // A new grant must never silently reuse the previous capture target.
            releaseSession()
        }
        try {
            petContext = localized(this, intent.getStringExtra("language"))
            sessionId = requireNotNull(intent.getStringExtra("session"))
            val channel = "borzoi_capture"
            val title = petContext.getString(R.string.pet_title)
            if (Build.VERSION.SDK_INT >= 26) {
                val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                nm.createNotificationChannel(NotificationChannel(channel, title, NotificationManager.IMPORTANCE_LOW))
            }
            val stop = PendingIntent.getService(this, 0, Intent(this, BorzoiService::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val notification = NotificationCompat.Builder(this, channel)
                .setSmallIcon(android.R.drawable.ic_menu_camera).setContentTitle(title)
                .addAction(0, petContext.getString(R.string.pet_stop), stop).setOngoing(true).build()
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(48403, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
            } else startForeground(48403, notification)
            val manager = getSystemService(MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val session = requireNotNull(manager.getMediaProjection(Activity.RESULT_OK, grant))
            projection = session
            val listener = object : MediaProjection.Callback() {
                override fun onStop() {
                    if (projection === session) stopSelf()
                }
                override fun onCapturedContentResize(width: Int, height: Int) {
                    if (projection === session && width > 0 && height > 0) {
                        aspect = width.toDouble() / height
                    }
                }
            }
            callback = listener
            session.registerCallback(listener, main)
            val (w, h) = size()
            display = requireNotNull(session.createVirtualDisplay("Borzoi", w, h,
                resources.displayMetrics.densityDpi, DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                null, null, main))
            showPet(intent.getIntExtra("scale", 100).coerceIn(75, 150))
            react = { token, caption, level, sound, bark, fullText, duration ->
                if (token == sessionId && preview == null && reader == null) {
                    runCatching { showReaction(caption, level.coerceIn(-1, 5), sound, bark, fullText, duration) }
                        .onFailure { hideReaction() }
                }
            }
            Toast.makeText(this, title, Toast.LENGTH_SHORT).show()
        } catch (_: Exception) {
            Toast.makeText(this, petContext.getString(R.string.pet_error), Toast.LENGTH_SHORT).show()
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun size(): Pair<Int, Int> {
        val metrics = resources.displayMetrics
        val ratio = if (aspect > 0) aspect else metrics.widthPixels.toDouble() / metrics.heightPixels
        return if (ratio > 1) 1280 to max(1, (1280 / ratio).roundToInt())
            else max(1, (1280 * ratio).roundToInt()) to 1280
    }

    @Suppress("DEPRECATION")
    private fun params(width: Int, height: Int) = WindowManager.LayoutParams(width, height,
        if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else WindowManager.LayoutParams.TYPE_PHONE,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
        PixelFormat.TRANSLUCENT)

    @android.annotation.SuppressLint("ClickableViewAccessibility")
    private fun showPet(scale: Int) {
        val petWidth = dp(108 * scale / 100)
        val petHeight = (petWidth * 32f / 46f).roundToInt()
        val layout = params(petWidth, petHeight).apply {
            gravity = Gravity.TOP or Gravity.LEFT
            x = dp(12)
            y = dp(150)
        }
        val dog = ImageView(this).apply {
            contentDescription = petContext.getString(R.string.pet_title)
            setImageBitmap(portrait())
            setOnClickListener {
                if (busy) return@setOnClickListener
                interacted()
                when {
                    motion.active?.startsWith("sleep-") == true -> {
                        if (motion.active == "sleep-wake") animateOnce("pet")
                        else animateOnce("sleep-wake")
                    }
                    pendingTap -> {
                        pendingTap = false
                        main.removeCallbacks(singleTap)
                        animateOnce("pet")
                    }
                    else -> {
                        pendingTap = true
                        animateOnce("tap")
                        main.postDelayed(singleTap, ViewConfiguration.getDoubleTapTimeout().toLong())
                    }
                }
            }
            setOnLongClickListener {
                pendingTap = false
                if (!busy && panel == null) runCatching { menu() }.onFailure { failed() }
                true
            }
        }
        val slop = ViewConfiguration.get(this).scaledTouchSlop
        var downX = 0f
        var downY = 0f
        var x0 = 0
        var y0 = 0
        var dragging = false
        dog.setOnTouchListener { v, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    touching = true
                    main.removeCallbacks(singleTap)
                    interacted()
                    hideReaction()
                    downX = event.rawX
                    downY = event.rawY
                    x0 = layout.x
                    y0 = layout.y
                    dragging = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - downX
                    val dy = event.rawY - downY
                    if (dragging || hypot(dx, dy) > slop) {
                        if (!dragging) {
                            dragging = true
                            pendingTap = false
                            if (!busy && motion.active != "wait") {
                                animateOnce("drag-lift") {
                                    if (!motion.play(dog, "drag-loop")) idleMotion()
                                }
                            }
                            val cancel = MotionEvent.obtain(event)
                            cancel.action = MotionEvent.ACTION_CANCEL
                            v.onTouchEvent(cancel)
                            cancel.recycle()
                        }
                        val m = resources.displayMetrics
                        layout.x = (x0 + dx).roundToInt().coerceIn(0, max(0, m.widthPixels - petWidth))
                        layout.y = (y0 + dy).roundToInt().coerceIn(0, max(0, m.heightPixels - petHeight))
                        wm.updateViewLayout(v, layout)
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    touching = false
                    interacted()
                    if (event.actionMasked == MotionEvent.ACTION_CANCEL) pendingTap = false
                    if (dragging && motion.active?.startsWith("drag-") == true) {
                        animateOnce("drag-land")
                    }
                }
            }
            dragging
        }
        wm.addView(dog, layout)
        pet = dog
        interacted()
        idleMotion()
    }

    private var bubble: View? = null
    private var player: android.media.MediaPlayer? = null
    private val feedback = Handler(Looper.getMainLooper())

    private fun hideReaction() {
        feedback.removeCallbacksAndMessages(null)
        player?.release()
        player = null
        bubble?.let { runCatching { wm.removeViewImmediate(it) } }
        bubble = null
        if (motion.active?.startsWith("score-") == true) idleMotion()
    }

    private val bubbleFont by lazy {
        runCatching { Typeface.createFromAsset(assets, "borzoi-font/unifont.otf") }.getOrNull()
    }

    private fun showReaction(caption: String, level: Int, sound: Boolean, bark: String?, fullText: String, duration: Int) {
        val dog = pet ?: return
        pendingTap = false
        main.removeCallbacks(singleTap)
        interacted()
        hideReaction()
        val point = IntArray(2)
        dog.getLocationOnScreen(point)
        val screen = resources.displayMetrics.widthPixels
        val center = point[0] + dog.width / 2
        val dogY = (dog.layoutParams as WindowManager.LayoutParams).y
        val root = android.widget.FrameLayout(this)
        val layout = params(1, 1).apply { gravity = Gravity.TOP or Gravity.LEFT }
        val dismiss = Runnable { hideReaction() }
        fun render(expanded: Boolean) {
            feedback.removeCallbacks(dismiss)
            val width = min(dp(if (expanded) 324 else 232), screen - dp(24))
            val left = (center - width / 2).coerceIn(0, max(0, screen - width))
            val roomBelow = resources.displayMetrics.heightPixels - dogY - dog.height
            val below = dogY < roomBelow
            val limit = max(dp(72), (if (below) roomBelow else dogY) - dp(10))
            val label = BorzoiBubble(this, if (expanded) fullText else caption,
                level, center - left, below, bubbleFont).apply {
                if (expanded) {
                    maxLines = Int.MAX_VALUE
                    ellipsize = null
                }
                setOnClickListener {
                    if (bubble === root) runCatching { render(!expanded) }.onFailure { hideReaction() }
                }
                setOnLongClickListener { hideReaction(); true }
            }
            val content = android.widget.ScrollView(this).apply {
                addView(label, -1, -2)
                measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(limit, View.MeasureSpec.AT_MOST))
            }
            root.removeAllViews()
            root.addView(content)
            layout.width = width
            layout.height = content.measuredHeight
            layout.x = left
            layout.y = if (below) dogY + dog.height + dp(3)
                else max(0, dogY - layout.height - dp(3))
            if (bubble === root) wm.updateViewLayout(root, layout)
            if (!expanded) feedback.postDelayed(dismiss, duration.coerceIn(3000, 15000).toLong())
        }
        render(false)
        root.alpha = 0f
        wm.addView(root, layout)
        bubble = root
        root.animate().alpha(1f).setDuration(150).start()

        main.removeCallbacks(replyWaitTimeout)
        if (level < 0) {
            animateOnce("answer")
            return
        }
        if (!motion.play(dog, "score-$level") { idleMotion() }) idleMotion()
        if (level == 0) return
        // Irregular clusters, with a lower last bark, rather than a metronome.
        val beats = longArrayOf(0, 450, 1080, 1520, 2030)
        val rates = floatArrayOf(1f, 1.08f, .97f, 1.06f, .9f)
        var silenced = !sound
        repeat(if (bark == "custom") 1 else level) { index ->
            feedback.postDelayed({
                if (!silenced) {
                    player?.release()
                    player = playBark(petContext, rates[index], bark)
                    silenced = player == null
                }
            }, beats[index])
        }
    }

    // Only exclude the pet while our own projection is collecting its frame.
    private fun excludePetFromCapture(exclude: Boolean) {
        val dog = pet ?: return
        val layout = dog.layoutParams as WindowManager.LayoutParams
        val flag = WindowManager.LayoutParams.FLAG_SECURE
        val flags = if (exclude) layout.flags or flag else layout.flags and flag.inv()
        if (flags == layout.flags) return
        layout.flags = flags
        runCatching { wm.updateViewLayout(dog, layout) }
    }

    private var panel: View? = null

    private fun closePanel() {
        panel?.let { runCatching { wm.removeViewImmediate(it) } }
        panel = null
    }

    private fun panelBody() = android.widget.LinearLayout(this).apply {
        orientation = android.widget.LinearLayout.VERTICAL
        setPadding(dp(9), dp(9), dp(9), dp(9))
        background = android.graphics.drawable.GradientDrawable().apply {
            setColor(0xFFFFF1D8.toInt())
            setStroke(dp(3), 0xFF472338.toInt())
        }
    }

    private fun android.widget.LinearLayout.option(label: Int, action: () -> Unit) {
        addView(android.widget.TextView(context).apply {
            text = petContext.getString(label)
            typeface = bubbleFont
            textSize = 17f
            setTextColor(0xFF472338.toInt())
            gravity = Gravity.CENTER
            minHeight = dp(46)
            setOnClickListener { action() }
        }, -1, -2)
    }

    private fun openPanel(body: View, width: Int, cancel: () -> Unit) {
        val root = object : android.widget.ScrollView(this) {
            override fun dispatchKeyEvent(event: KeyEvent): Boolean {
                if (event.keyCode != KeyEvent.KEYCODE_BACK) return super.dispatchKeyEvent(event)
                if (event.action == KeyEvent.ACTION_UP) cancel()
                return true
            }
        }
        root.addView(body, -1, -2)
        val layout = params(min(dp(width), resources.displayMetrics.widthPixels - dp(24)), -2).apply {
            gravity = Gravity.CENTER
            flags = WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
        }
        root.setOnTouchListener { _, event ->
            if (event.actionMasked == MotionEvent.ACTION_OUTSIDE) {
                cancel()
                true
            } else false
        }
        wm.addView(root, layout)
        panel = root
    }

    private fun menu() {
        val body = panelBody()
        val dog = pet ?: return
        busy = true
        fun cancel() {
            closePanel()
            busy = false
        }
        fun choose(mode: String) {
            closePanel()
            // Wait until the menu has left the compositor before sampling.
            dog.postOnAnimation {
                dog.postOnAnimation { if (pet === dog && busy) capture(mode) }
            }
        }
        body.option(R.string.pet_rate) { choose("rate") }
        body.option(R.string.pet_ask) { choose("ask") }
        body.option(R.string.pet_explain) { choose("explain") }
        body.option(R.string.pet_translate) { choose("translate") }
        body.option(R.string.pet_sleep) {
            cancel()
            animateOnce("sleep-enter") {
                if (!motion.play(dog, "sleep-loop")) idleMotion()
            }
        }
        body.option(R.string.pet_stop) { cancel(); stopSelf() }
        body.option(android.R.string.cancel) { cancel() }
        openPanel(body, 210, ::cancel)
    }

    private fun question(bitmap: Bitmap) {
        val body = panelBody()
        val field = android.widget.EditText(this).apply {
            hint = petContext.getString(R.string.pet_ask)
            setTextColor(0xFF472338.toInt())
            setHintTextColor(0xFF866363.toInt())
            minLines = 2
            maxLines = 5
            inputType = android.text.InputType.TYPE_CLASS_TEXT or
                android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE
        }
        body.addView(ImageView(this).apply {
            setImageBitmap(bitmap)
            scaleType = ImageView.ScaleType.FIT_CENTER
        }, -1, dp(84))
        body.addView(field, -1, -2)
        fun cancel() {
            closePanel()
            busy = false
            idleMotion()
        }
        body.option(R.string.pet_send) {
            val text = field.text.toString().trim()
            if (text.isNotEmpty()) {
                closePanel()
                runCatching { showPreview(bitmap, "ask", text) }.onFailure { failed() }
            } else field.requestFocus()
        }
        body.option(android.R.string.cancel) { cancel() }
        openPanel(body, 320, ::cancel)
        field.requestFocus()
        field.post {
            if (field.isAttachedToWindow) {
                val keyboard = getSystemService(INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager
                keyboard.showSoftInput(field, 0)
            }
        }
    }

    private fun capture(mode: String = "rate") {
        hideReaction()
        busy = true
        excludePetFromCapture(true)
        main.removeCallbacks(replyWaitTimeout)
        pet?.let { dog ->
            fun scanning() {
                if (pet !== dog || !busy) return
                if (!motion.play(dog, "capture") { idleMotion() }) idleMotion()
            }
            scanning()
        }
        try {
            val (w, h) = size()
            val source = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2)
            reader = source
            source.setOnImageAvailableListener({ stream ->
                if (reader !== stream) return@setOnImageAvailableListener
                val frame = try {
                    stream.acquireLatestImage()
                } catch (_: Exception) {
                    failed()
                    return@setOnImageAvailableListener
                } ?: return@setOnImageAvailableListener
                main.removeCallbacks(timeout)
                excludePetFromCapture(false)
                stream.setOnImageAvailableListener(null, null)
                reader = null
                runCatching { display?.setSurface(null) }
                val owner = pet
                encoder.execute {
                    val bitmap = runCatching {
                        frame.use {
                            val plane = it.planes.first()
                            val padded = Bitmap.createBitmap(plane.rowStride / 4, h, Bitmap.Config.ARGB_8888)
                            padded.copyPixelsFromBuffer(plane.buffer)
                            Bitmap.createBitmap(padded, 0, 0, w, h)
                        }
                    }.getOrNull()
                    stream.close()
                    main.post {
                        if (owner == null || pet !== owner) return@post
                        try {
                            val image = requireNotNull(bitmap)
                            if (mode == "ask") question(image) else showPreview(image, mode)
                        } catch (_: Exception) { failed() }
                    }
                }
            }, main)
            display?.resize(w, h, resources.displayMetrics.densityDpi)
            display?.setSurface(source.surface)
            main.postDelayed(timeout, 3500)
        } catch (_: Exception) { failed() }
    }

    private val timeout = Runnable { failed() }
    private fun failed() {
        finishCapture()
        idleMotion()
        Toast.makeText(this, petContext.getString(R.string.pet_error), Toast.LENGTH_SHORT).show()
    }

    private fun finishCapture() {
        excludePetFromCapture(false)
        main.removeCallbacks(timeout)
        runCatching { display?.setSurface(null) }
        reader?.close()
        reader = null
        busy = false
    }

    private var submission: Runnable? = null

    private fun dismissPreview() {
        submission?.let { main.removeCallbacks(it) }
        submission = null
        preview?.let { wm.removeViewImmediate(it) }
        preview = null
        busy = false
        if (motion.active == "tap" || motion.active == "capture") idleMotion()
    }

    private fun showPreview(bitmap: Bitmap, mode: String, question: String = "") {
        val dog = requireNotNull(pet)
        val session = requireNotNull(sessionId)
        val point = IntArray(2)
        dog.getLocationOnScreen(point)
        val width = dp(92)
        val height = dp(110)
        val layout = params(width, height).apply {
            gravity = Gravity.TOP or Gravity.LEFT
            x = if (point[0] < resources.displayMetrics.widthPixels / 2)
                point[0] + dog.width + dp(4) else point[0] - width - dp(4)
            y = max(0, (dog.layoutParams as WindowManager.LayoutParams).y - dp(16))
        }
        val card = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            background = android.graphics.drawable.GradientDrawable().apply {
                cornerRadius = dp(16).toFloat()
                setColor(Color.parseColor("#F332293F"))
                setStroke(dp(1), Color.parseColor("#99FFE6CE"))
            }
            setPadding(dp(6), dp(6), dp(6), dp(4))
            contentDescription = petContext.getString(R.string.pet_dismiss)
            addView(ImageView(context).apply {
                setImageBitmap(bitmap)
                scaleType = ImageView.ScaleType.FIT_CENTER
            }, dp(80), dp(76))
            addView(android.widget.TextView(context).apply {
                text = petContext.getString(R.string.pet_dismiss)
                setTextColor(Color.parseColor("#FFF1DB"))
                textSize = 11f
                gravity = Gravity.CENTER
            })
            setOnClickListener { dismissPreview() }
            alpha = 0f
            scaleX = .85f
            scaleY = .85f
        }
        wm.addView(card, layout)
        preview = card
        busy = true
        card.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(150).start()
        val submit = Runnable {
            dismissPreview()
            busy = true
            waitMotion()
            encoder.execute {
                val jpeg = runCatching {
                    ByteArrayOutputStream().use {
                        check(bitmap.compress(Bitmap.CompressFormat.JPEG, 90, it))
                        it.toByteArray()
                    }
                }.getOrNull()
                main.post {
                    if (sessionId != session || pet !== dog) return@post
                    fun complete(status: String?) {
                        if (sessionId != session || pet !== dog) return
                        busy = false
                        val label = when (status) {
                            "sent" -> R.string.pet_sent
                            "queued" -> R.string.pet_queued
                            "changed" -> R.string.pet_changed
                            else -> R.string.pet_failed
                        }
                        Toast.makeText(this, petContext.getString(label), Toast.LENGTH_SHORT).show()
                        if (status == "changed") stopSelf()
                        else if (status != "sent" && status != "queued" && motion.active == "wait") idleMotion()
                    }
                    val bridge = channel
                    if (jpeg == null || bridge == null) {
                        complete(null)
                        return@post
                    }
                    try {
                        bridge.invokeMethod("capture", mapOf("session" to session, "jpeg" to jpeg,
                            "mode" to mode, "question" to question),
                            object : MethodChannel.Result {
                                override fun success(result: Any?) = complete(result as? String)
                                override fun error(code: String, message: String?, details: Any?) = complete(null)
                                override fun notImplemented() = complete(null)
                            })
                    } catch (_: Exception) { complete(null) }
                }
            }
        }
        submission = submit
        main.postDelayed(submit, 1000)
    }

    private fun releaseSession() {
        closePanel()
        pendingTap = false
        touching = false
        react = null
        hideReaction()
        main.removeCallbacksAndMessages(null)
        finishCapture()
        dismissPreview()
        motion.stop()
        pet?.let { wm.removeViewImmediate(it) }
        pet = null
        display?.release()
        display = null
        callback?.let { projection?.unregisterCallback(it) }
        callback = null
        projection?.stop()
        projection = null
        aspect = 0.0
        sessionId = null
    }

    override fun onDestroy() {
        releaseSession()
        encoder.shutdown()
        super.onDestroy()
    }

    private val poses = mutableMapOf<Int, Bitmap>()

    private fun portrait(pose: Int = -1): Bitmap = poses.getOrPut(pose) {
        val pixels = listOf(
            "            +           ",
            "    +      +*+          ",
            "            +           ",
            "        #####           ",
            "      ##wwwww##         ",
            "     #wwwwwwwww#        ",
            "    #sswww#www#s#       ",
            "   #ss#ww#*#w#*#s#      ",
            "   #ss#www#www#w#s#     ",
            "   #s#wwppwwwwpp#s#  #  ",
            "    #wwwwwwwwwww##  #w# ",
            "    #wwwwwww#www####ww# ",
            "   #wwwwwww#wwwwwwwww#  ",
            "   #wwwwww#wwwwwwwwww#  ",
            "  #wwwwww#wwwwwwwwww#   ",
            "  #wwwww#sswwsswwssw#   ",
            " #wwwww# ##ww##ww##w#   ",
            " #wwww#   #ww##ww# #    ",
            " #www#     ##  ##       ",
            " ###w#                  ",
            "  ###                   "
        )
        val bmp = Bitmap.createBitmap(24, 24, Bitmap.Config.ARGB_8888)
        val colors = mapOf('#' to "#482534", 's' to "#D7AD9A", 'w' to "#FFF1D9",
            'p' to "#FF977C", '+' to "#FFCA69", '*' to "#FFFFFF")
        // Edit the 24px sprite before scaling so the outline stays crisp.
        val grid = Array(24) { CharArray(24) { ' ' } }
        pixels.forEachIndexed { y, row -> row.toCharArray().copyInto(grid[y + 1]) }
        fun stamp(x: Int, y: Int, vararg rows: String) {
            rows.forEachIndexed { dy, row ->
                row.forEachIndexed { dx, c -> if (c != '.') grid[y + dy][x + dx] = c }
            }
        }
        when (pose) {
            0 -> stamp(9, 7, "wwwwwww", "###w###", "wwwwwww")
            1 -> {
                grid.forEach { it.fill(' ') }
                stamp(2, 3, "    #####", "  ##wwwww##", " #wwwwwwwww#", "#ssww#wwwwww#", "#s#w#*#wwwwws#", "#s#ww#www#wwss#", "##wwppww#*#w#s#", " #wwwwwww#ww#s#    #", " #wwwwwwppww###   #w#", "  #wwwwwwwww######ww#", "  #wwwwww#wwwwwwwww#", "   #wwww#wwwwwwwwww#", "   #wwww#sswwsswwss#", "    #www# #ww##ww##", "    #www# #ww##ww#", "    #www#  ##  ##", "     ###", "     ###")
                stamp(19, 2, "+++", "  +", " ++", " + ", "   ", " + ")
            }
            2 -> {
                stamp(4, 1, ".#..", "#s#.", "#ss#", "#ss#", "#sw#")
                stamp(14, 1, "..#.", ".#s#", "#ss#", "#ss#", "#ws#")
                for (y in 22 downTo 18) {
                    for (x in 0..7) grid[y][x] = grid[y-1][x+1]
                }
                stamp(18, 3, ".+.", "..+", ".+.")
            }
            3 -> {
                stamp(10, 16, "wwsss", "w####", "##   ", "     ")
                stamp(14, 6, "......###", ".....#www#", ".....#pwp#", "....#wwpw#", "....#www#", "...#www#", "..#www#", ".#www#", "#www#", "sww#", "sw#")
                stamp(18, 2, ".+.", "..+", "+..")
            }
            4 -> {
                stamp(4, 2, "..#..#.#.#..#", ".#w##w#w#w##w#", ".#wwwwwwwwwww#")
                stamp(9, 7, "#wwwww#", "w#www#w", "ww#w#ww")
                stamp(5, 14, "..###", ".#pp#", "#pp#.", "###..")
                stamp(0, 6, "+.+", ".+.", "+.+")
                stamp(19, 6, "+.+", ".+.", "+.+")
            }
            5, 6 -> {
                grid.forEach { it.fill(' ') }
                stamp(0, 10, "...........########", ".......####wwwwwwww##", "....###wwwwwwwwwwwssw#", "..##wwwwwwwwwwwwwwwsw#", "##wwwwwwww#ww#wwwwww#", "##wwwww#www##wwwwww#", "..######wwwwww#####", ".......#sswws#", "........#####")
                stamp(7, 12, "#w#", "w#w", "#w#")
                for (x in listOf(11, 14, 17, 20)) {
                    val high = (x % 2 == 0) == (pose == 5)
                    stamp(x, if (high) 5 else 7, ".#.", "#p#", "#w#", "#w#", "#w#", "#w#", "#w#")
                }
                stamp(3, 5, ".+.", "+*+", ".+.")
                stamp(6, 2, "++", ".+", "+.", ".+")
            }
        }
        grid.forEachIndexed { y, row ->
            row.forEachIndexed { x, c -> colors[c]?.let { bmp.setPixel(x, y, Color.parseColor(it)) } }
        }
        Bitmap.createScaledBitmap(bmp, dp(72), dp(72), false)
    }
}
