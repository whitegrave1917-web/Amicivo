package com.cuplivo.cuplivo

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.BitmapDrawable
import android.os.Handler
import android.widget.ImageView

/** Display-only player for the Borzoi overlay; owns only its own frame callback. */
internal class BorzoiMotion(private val context: Context, private val handler: Handler) {
    private data class Spec(val durations: LongArray, val loop: Boolean)
    private val specs = mapOf(
        "answer" to Spec(longArrayOf(100, 105, 140, 170, 100, 160, 230, 240), false),
        "idle-yawn" to Spec(longArrayOf(180, 90, 100, 420, 110, 95, 190, 240), false),
        "idle-scratch" to Spec(longArrayOf(180, 110, 85, 90, 85, 90, 120, 100, 135, 200), false),
        "idle-stretch" to Spec(longArrayOf(220, 130, 140, 480, 135, 130, 220), false),
        "idle-chase" to Spec(longArrayOf(170, 120, 115, 100, 90, 90, 90, 100, 110, 260), false),
        "sleep-enter" to Spec(longArrayOf(180, 210, 170, 190, 260), false),
        "sleep-loop" to Spec(longArrayOf(380, 380, 420, 420, 430, 450), true),
        "sleep-wake" to Spec(longArrayOf(150, 115, 115, 130, 220), false),
        "drag-lift" to Spec(longArrayOf(65, 85, 95), false),
        "drag-loop" to Spec(longArrayOf(105, 115, 100, 120), true),
        "drag-land" to Spec(longArrayOf(90, 110, 135, 230), false),
        "pet" to Spec(longArrayOf(100, 110, 140, 165, 170, 170, 160, 220), false),
        "score-0" to Spec(longArrayOf(340, 110, 165, 105, 150, 480), false),
        "score-1" to Spec(longArrayOf(330, 120, 170, 310, 140, 430), false),
        "score-2" to Spec(longArrayOf(300, 120, 95, 110, 130, 385), false),
        "score-3" to Spec(longArrayOf(300, 120, 95, 110, 95, 110, 95, 110, 130, 385), false),
        "score-4" to Spec(longArrayOf(300, 120, 95, 110, 95, 110, 95, 110, 95, 110, 95, 110, 130, 385), false),
        "idle" to Spec(longArrayOf(840, 155, 100, 100, 95, 120, 810), true),
        "tap" to Spec(longArrayOf(1, 55, 95, 110, 65, 1), false),
        "capture" to Spec(longArrayOf(1, 110, 90, 90, 120, 100, 240), false),
        "wait" to Spec(longArrayOf(310, 310, 110, 260, 310), true),
        "score-5" to Spec(longArrayOf(260, 110, 80, 65, 65, 90, 80, 65, 60, 80, 145, 95, 245, 210, 430), false),
    )
    private val cached = mutableMapOf<String, List<Bitmap>>()
    private var tick: Runnable? = null
    var active: String? = null
        private set

    fun stop() {
        tick?.let { handler.removeCallbacks(it) }
        tick = null
        active = null
    }

    fun play(view: ImageView, name: String, onEnd: (() -> Unit)? = null): Boolean {
        val spec = specs[name] ?: return false
        val frames = cached[name] ?: runCatching {
            val sheet = if (name == "answer") "tap" else name
            val atlas = context.assets.open("borzoi/$sheet.png").use {
                requireNotNull(BitmapFactory.decodeStream(it))
            }
            val indices = if (name == "answer") listOf(0, 1, 2, 5, 1, 3, 4, 5)
                else spec.durations.indices.toList()
            require(atlas.width == 46 * (indices.max() + 1) && atlas.height == 32)
            indices.map { index -> Bitmap.createBitmap(atlas, index * 46, 0, 46, 32) }
                .also { cached[name] = it }
        }.getOrNull() ?: return false
        stop()
        active = name
        var index = 0
        val advance = object : Runnable {
            override fun run() {
                if (tick !== this || !view.isAttachedToWindow) return
                if (index == frames.size) {
                    if (!spec.loop) {
                        tick = null
                        active = null
                        onEnd?.invoke()
                        return
                    }
                    index = 0
                }
                view.setImageDrawable(BitmapDrawable(context.resources, frames[index]).apply {
                    setFilterBitmap(false)
                })
                handler.postDelayed(this, spec.durations[index++])
            }
        }
        tick = advance
        advance.run()
        return true
    }
}
