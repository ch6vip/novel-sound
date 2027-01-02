package com.fqapp.fqapp

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin

/** Same geometry as ReaderPageCurlGeometry, in physical pixels. */
internal class ReaderEpubFold(
    width: Float, height: Float, progress: Float, forward: Boolean, originY: Float, density: Float,
) {
    private val lift = sin(PI * progress).toFloat()
    private val corner = if (forward) (abs(originY - .5f) * 6 - 1).coerceIn(0f, 1f) else 0f
    private val tilt = minOf(height * .16f, width * .27f) * corner * lift
    private val x = width * (if (forward) 1 - progress else progress)
    val top = x + if (originY < .5f) 0f else tilt
    val bottom = x + if (originY < .5f) tilt else 0f
    val bend = minOf(width * .05f, 24 * density) * lift
    val shadowWidth = minOf(32 * density, width * .08f) * (.45f + .55f * lift)
    val strength = (lift * 3.5f).coerceIn(0f, 1f)
}

// A chapter boundary or a slow WebView can leave the destination unavailable.
// Keep only a narrow fold visible until a real page can be revealed.
internal fun readerEpubDragProgress(requested: Float, hasPreview: Boolean): Float =
    requested.coerceIn(0f, if (hasPreview) .98f else .08f)

// Prefer the last reading direction. At an edge only the reverse is local.
internal fun readerEpubNeighbour(index: Int, count: Int, direction: Int): Int? {
    if (index !in 0 until count || count < 2) return null
    return if (index + direction in 0 until count) direction else -direction
}

internal class ReaderEpubPresentation<T> {
    private var pending: T? = null

    fun hold(value: T, animating: Boolean): Boolean {
        pending = if (animating) value else null
        return animating
    }

    fun finish(): T? = pending.also { clear() }
    fun clear() { pending = null }
}
