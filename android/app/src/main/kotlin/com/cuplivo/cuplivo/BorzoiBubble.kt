package com.cuplivo.cuplivo

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.widget.TextView
import kotlin.math.roundToInt

internal class BorzoiBubble(
    context: Context, caption: String, private val level: Int,
    private val tip: Int, private val below: Boolean, font: Typeface?
) : TextView(context) {
    private val unit = (resources.displayMetrics.density * 2).roundToInt().coerceAtLeast(1)
    private val ink = Paint()
    private val prefix = "🐾 $level/5 · "
    private val rated = caption.startsWith(prefix)

    init {
        val scaled = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 16f, resources.displayMetrics)
        if (font != null) typeface = font
        // Map one 16px Unifont cell to an integer number of device pixels.
        val cell = (scaled / 16).roundToInt().coerceAtLeast(1) * 16
        setTextSize(TypedValue.COMPLEX_UNIT_PX, cell.toFloat())
        text = if (rated) "$level/5\n${caption.removePrefix(prefix)}" else caption
        contentDescription = caption
        setTextColor(0xFF482736.toInt())
        gravity = Gravity.LEFT or Gravity.TOP
        setLineSpacing(unit.toFloat(), 1f)
        maxLines = if (rated) 5 else 4
        ellipsize = TextUtils.TruncateAt.END
        setPadding(7 * unit, (if (below) 11 else 5) * unit,
            7 * unit, (if (below) 6 else 12) * unit)
    }

    override fun onDraw(canvas: Canvas) {
        val meterY = if (rated) paddingTop + (layout.getLineBottom(0) - 6 * unit) / 2 else -1
        drawBubble(width, height, unit, tip, below, meterY, level) { x, y, w, h, color ->
            ink.color = color
            canvas.drawRect(x.toFloat(), y.toFloat(), (x + w).toFloat(), (y + h).toFloat(), ink)
        }
        super.onDraw(canvas)
    }
}

// Stepped corners and a tail share the same grid, including at the screen edges.
internal fun drawBubble(
    width: Int, height: Int, u: Int, tip: Int, below: Boolean, meterY: Int, level: Int,
    rect: (Int, Int, Int, Int, Int) -> Unit
) {
    val top = if (below) 6 * u else 0
    val bottom = height - (if (below) 2 else 8) * u
    val center = tip.coerceIn(minOf(13 * u, width / 2), maxOf(width - 13 * u, width / 2))
    fun layer(inset: Int, offset: Int, color: Int) {
        val edge = inset * u
        val radius = 4 * u - edge
        val y = top + offset + edge
        val h = bottom - top - 2 * edge
        rect(edge, y + radius, width - 2 * edge, h - 2 * radius, color)
        rect(edge + radius, y, width - 2 * (edge + radius), h, color)
        rect(edge + u, y + u, width - 2 * (edge + u), h - 2 * u, color)
        for (i in -inset until 6 - 2 * inset) {
            val half = (7 - i - 2 * inset) * u
            val row = if (below) top - (i + 1) * u else bottom + i * u
            rect(center - half, row + offset, 2 * half, u, color)
        }
    }
    layer(0, 2 * u, 0x99371C31.toInt())
    layer(0, 0, 0xFF472338.toInt())
    layer(1, 0, 0xFFF2BD89.toInt())
    layer(2, 0, 0xFFFFF1D8.toInt())
    if (meterY < 0 || width < 85 * u) return
    val rows = intArrayOf(0x36, 0x7f, 0x7f, 0x3e, 0x1c, 0x08)
    for (n in 0..4) {
        val x = width - (54 - 10 * n) * u
        val color = if (n < level) 0xFFC34449.toInt() else 0xFFDBBFA7.toInt()
        rows.forEachIndexed { row, mask ->
            for (col in 0..6) if (mask and (1 shl col) != 0) {
                rect(x + col * u, meterY + row * u, u, u, color)
            }
        }
    }
}
