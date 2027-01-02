package com.fqapp.fqapp

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.os.SystemClock
import android.view.View
import android.view.animation.AccelerateDecelerateInterpolator
import android.widget.FrameLayout
import kotlin.math.hypot

/** Keep the live WebView attached for input and visual commits, but don't
 * composite its text behind a transparent page while snapshots are on screen. */
internal class ReaderEpubFrame(context: Context) : FrameLayout(context) {
    var turn: ReaderEpubTurnView? = null
        set(value) {
            if (field === value) return
            field?.let { removeView(it); it.close() }
            field = value
            if (value != null) addView(value, LayoutParams(-1, -1))
        }

    override fun drawChild(canvas: Canvas, child: View, drawingTime: Long): Boolean {
        if (turn != null && child !== turn) return false
        return super.drawChild(canvas, child, drawingTime)
    }
}

/** Advance only when the overlay is actually drawn. A delayed first frame or
 * a queued turn must never jump straight from the outgoing to the live page. */
internal class ReaderEpubTurnClock {
    private var last: Long? = null
    private var fraction = 0f
    var expedited = false

    fun advance(now: Long, duration: Long): Float {
        if (duration <= 0) return 1f
        val elapsed = (now - (last ?: now)).coerceAtLeast(0)
        last = now
        val period = if (expedited) minOf(90L, duration) else duration
        fraction = minOf(1f, fraction + minOf(.33f, elapsed.toFloat() / period))
        return fraction
    }
}

/** Snapshot equivalent of reader_page_curl.dart; the live WebView owns source positions. */
internal class ReaderEpubTurnView(
    context: Context,
    private var before: Bitmap?,
    private val direction: Int,
    private val style: String,
    private val background: Int,
    private val originY: Float = .5f,
) : View(context) {
    var onFold: ((Boolean, Float, Float) -> Unit)? = null
    private var after: Bitmap? = null
    private val clock = ReaderEpubTurnClock()
    private val easing = AccelerateDecelerateInterpolator()
    private var durationMs = 0L
    private var completion: (() -> Unit)? = null
    private var posted = false
    private val finish = Runnable {
        val callback = completion
        completion = null
        callback?.invoke()
    }
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    private var fingerProgress = 0f
    private var dragProgress = 0f
    private var rollingBack = false
    private var tapLift: ReaderEpubTurnClock? = null

    // A cold tap still has immediate visual feedback. Stop at the same safe
    // fold as a drag until real pixels arrive, then continue from that point.
    fun beginTap() {
        tapLift = ReaderEpubTurnClock()
        invalidate()
    }

    fun drag(progress: Float) {
        fingerProgress = progress
        dragProgress = readerEpubDragProgress(progress, after != null)
        invalidate()
    }

    fun preview(bitmap: Bitmap) {
        after = bitmap
        // Only a live drag catches up to the finger. After release showTarget
        // must animate from the visible fold, not the unrendered distance.
        dragProgress = readerEpubDragProgress(fingerProgress, true)
        invalidate()
    }

    // A preview can settle in parallel with the real WebView navigation.
    // Keep its final pixels until both the animation and visual commit finish.
    private var settlingPreview = false

    fun commitPreview(duration: Long) {
        val bitmap = after ?: return
        settlingPreview = true
        showTarget(bitmap, duration) { dragProgress = 1f }
    }

    fun awaitPreview(complete: () -> Unit): Boolean {
        if (!settlingPreview) return false
        if (completion == null) complete() else completion = complete
        return true
    }

    fun rollback(duration: Long, complete: () -> Unit) {
        rollingBack = true
        durationMs = (duration.coerceIn(0L, 2000L) * dragProgress).toLong()
        completion = complete
        invalidate()
    }

    fun showTarget(bitmap: Bitmap, duration: Long, complete: () -> Unit) {
        tapLift = null
        after = bitmap
        durationMs = (duration.coerceIn(0L, 2000L) * (1f - dragProgress)).toLong()
        completion = complete
        invalidate()
    }

    // Only a committed navigation request, never a raw pointer down, can
    // accelerate a turn. Leave WebView in charge of the complete gesture.
    fun expedite() { clock.expedited = true }

    fun close() {
        removeCallbacks(finish)
        completion = null
        before = null
        after = null
    }

    private fun drawPage(canvas: Canvas, bitmap: Bitmap?, x: Float = 0f, y: Float = 0f) {
        if (bitmap == null || bitmap.isRecycled) return
        canvas.drawBitmap(bitmap, null, RectF(x, y, x + width, y + height), brush)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val target = after
        if (completion == null) {
            tapLift?.let {
                val fraction = it.advance(SystemClock.uptimeMillis(), 80)
                dragProgress = fraction * readerEpubDragProgress(1f, false)
                if (fraction < 1f) postInvalidateOnAnimation()
            }
            drawFrame(canvas, target, dragProgress)
            return
        }
        val fraction = clock.advance(SystemClock.uptimeMillis(), durationMs)
        val end = if (rollingBack) 0f else 1f
        val t = if (style == "curl") fraction else easing.getInterpolation(fraction)
        drawFrame(canvas, target, dragProgress + (end - dragProgress) * t)
        if (fraction < 1f) {
            postInvalidateOnAnimation()
        } else if (!posted) {
            // Keep the final page through this draw. Removing a child inside
            // dispatchDraw or before the last frame exposes stale live pixels.
            posted = true
            postOnAnimation(finish)
        }
    }

    internal fun drawFrame(canvas: Canvas, target: Bitmap?, progress: Float) {
        if (style == "curl" && (progress <= .001f || progress >= .999f)) {
            val edge = if (direction > 0) 1 - progress else progress
            onFold?.invoke(direction > 0, edge, edge)
        }
        canvas.drawColor(background)
        if (progress <= .001f || (target == null && style != "curl")) { drawPage(canvas, before); return }
        if (progress >= .999f) { drawPage(canvas, target); return }
        val w = width.toFloat(); val h = height.toFloat(); val sign = if (direction >= 0) 1 else -1
        when (style) {
            "curl" -> drawCurl(canvas, target, progress, w, h)
            "cover" -> {
                val x = if (sign > 0) -w * progress else -w * (1 - progress)
                canvas.save()
                canvas.clipRect(w + x, 0f, w, h)
                drawPage(canvas, if (sign > 0) target else before)
                canvas.restore()
                drawPage(canvas, if (sign > 0) before else target, x)
            }
            "scroll" -> {
                drawPage(canvas, before, 0f, -sign * h * progress)
                drawPage(canvas, target, 0f, sign * h * (1 - progress))
            }
            else -> {
                drawPage(canvas, before, -sign * w * progress)
                drawPage(canvas, target, sign * w * (1 - progress))
            }
        }
    }

    private fun polygon(vararg coordinates: Float): Path = Path().apply {
        moveTo(coordinates[0], coordinates[1])
        var i = 2
        while (i < coordinates.size) { lineTo(coordinates[i], coordinates[i + 1]); i += 2 }
        close()
    }

    private fun drawCurl(canvas: Canvas, target: Bitmap?, progress: Float, w: Float, h: Float) {
        if (w <= 0 || h <= 0) return
        val density = resources.displayMetrics.density
        val fold = ReaderEpubFold(w, h, progress, direction > 0, originY, density)
        val topX = fold.top
        val bottomX = fold.bottom
        // Flutter extends the two ends of this fold into its header and footer.
        onFold?.invoke(direction > 0, topX / w, bottomX / w)
        val side = if (direction > 0) w else 0f
        val flat = w - side
        val visible = polygon(flat, 0f, topX, 0f, bottomX, h, flat, h)
        val incoming = polygon(topX, 0f, side, 0f, side, h, bottomX, h)
        val flap = Path().apply {
            moveTo(topX, 0f)
            lineTo(side, 0f)
            quadTo(side - direction * fold.bend, h / 2, side, h)
            lineTo(bottomX, h)
            close()
        }
        val dx = topX - bottomX; val dy = -h
        val length = hypot(dx, dy).coerceAtLeast(.001f)
        val nx = -dy / length; val ny = dx / length; val dot = nx * bottomX + ny * h
        val reflection = Matrix().apply { setValues(floatArrayOf(
            1 - 2 * nx * nx, -2 * nx * ny, 2 * dot * nx,
            -2 * nx * ny, 1 - 2 * ny * ny, 2 * dot * ny,
            0f, 0f, 1f,
        )) }
        // The destination, flat paper and reflected flap must be disjoint:
        // transparent pixels show the reader texture, never another line of text.
        if (Color.alpha(background) < 255) {
            val reflected = Path(flap).apply { transform(reflection) }
            visible.op(reflected, Path.Op.DIFFERENCE)
        }
        canvas.save(); canvas.clipPath(incoming); drawPage(canvas, target ?: before); canvas.restore()
        canvas.save(); canvas.clipPath(visible); drawPage(canvas, before); canvas.restore()
        canvas.save(); canvas.concat(reflection); canvas.clipPath(flap)
        if (Color.alpha(background) < 255) {
            // Do not lay a solid wash over a custom image or transparent paper.
            brush.alpha = 76
            drawPage(canvas, before)
            brush.alpha = 255
        } else {
            drawPage(canvas, before)
            canvas.drawColor(paperWash)
        }
        canvas.restore()
        val x = nx * direction * fold.shadowWidth
        val y = ny * direction * fold.shadowWidth
        shadow(canvas, topX, bottomX, h, x, y, fold.strength, false)
        shadow(canvas, topX, bottomX, h, -x, -y, fold.strength, true)
    }

    private val paperWash = run {
        val dark = Color.luminance(background) < .25f
        val tint = if (dark) 255 else 0
        val weight = if (dark) 15 else 12
        fun blend(c: Int) = (c * (255 - weight) + tint * weight) / 255
        Color.argb(201,
            blend(Color.red(background)), blend(Color.green(background)), blend(Color.blue(background)))
    }

    private fun shadow(canvas: Canvas, top: Float, bottom: Float, h: Float,
                       dx: Float, dy: Float, strength: Float, back: Boolean) {
        val middleX = (top + bottom) / 2
        fun ink(alpha: Float, c: Int = 0) = Color.argb((255 * alpha * strength).toInt(), c, c, c)
        val colors = if (back) intArrayOf(ink(.22f), ink(.085f, 255), 0x00ffffff)
            else intArrayOf(ink(.38f), ink(.12f), 0)
        brush.shader = LinearGradient(middleX, h / 2, middleX + dx, h / 2 + dy,
            colors, floatArrayOf(0f, if (back) .36f else .4f, 1f), Shader.TileMode.CLAMP)
        canvas.drawPath(polygon(top, 0f, bottom, h, bottom + dx, h + dy, top + dx, dy), brush)
        brush.shader = null
    }
}
