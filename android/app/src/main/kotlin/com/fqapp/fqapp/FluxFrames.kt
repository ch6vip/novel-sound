package com.fqapp.fqapp

import java.lang.ref.WeakReference
import kotlin.math.sqrt

/** UI-thread only. SDK pages may disappear on reflow or budget eviction.
 * Never keep their chapter resources alive just to key a raster. */
internal class FluxFrames<P : Any, B : Any>(val budget: Long) {
    private class Frame<P : Any, B>(page: P, val bitmap: B, val bytes: Long) {
        val key = WeakReference(page)
    }

    private var current: Frame<P, B>? = null
    private val neighbors = ArrayList<Frame<P, B>>(2)
    val visible get() = current?.bitmap
    val bytes get() = (current?.bytes ?: 0L) + neighbors.sumOf { it.bytes }
    val size get() = neighbors.size + if (current == null) 0 else 1
    var constrained = false
        private set
    var hits = 0
        private set

    // Trim before allocating. The visible frame stays attached until the new
    // one is complete. Android's renderer may still reference detached images.
    fun display(page: P, cost: Long, render: () -> B): B {
        require(cost in 1..budget)
        val old = current
        if (old?.key?.get() === page) return old.bitmap
        val index = neighbors.indexOfFirst { it.key.get() === page }
        val frame = if (index >= 0) {
            hits++
            neighbors.removeAt(index)
        } else {
            while (neighbors.isNotEmpty() && (size >= 3 || bytes + cost > budget)) {
                neighbors.removeAt(0)
            }
            require(bytes + cost <= budget) { "页面位图超出内存预算" }
            Frame(page, render(), cost)
        }
        current = frame
        if (!constrained && old?.key?.get() != null) neighbors.add(old)
        return frame.bitmap
    }

    // The caller supplies only the real reading-order neighbors. Never
    // evict a useful page to make room for speculative work.
    fun retain(pages: List<P>) {
        neighbors.removeAll { frame -> pages.none { it === frame.key.get() } }
    }

    fun warm(page: P, cost: Long, render: () -> B) {
        if (constrained || size >= 3 || cost !in 1..(budget - bytes) ||
            current?.key?.get() === page || neighbors.any { it.key.get() === page }) return
        neighbors.add(Frame(page, render(), cost))
    }

    fun trim(lowMemory: Boolean) {
        if (lowMemory) constrained = true
        neighbors.clear()
    }

    fun invalidate() {
        neighbors.clear()
        current?.key?.clear()
    }

    fun clear() {
        invalidate()
        current = null
    }

    data class RasterSize(val width: Int, val height: Int) {
        val bytes = cost(width, height)
    }

    // Reserve a second frame even with animations off: the outgoing bitmap
    // remains attached until the new page has been painted successfully.
    fun rasterSize(width: Int, height: Int): RasterSize {
        val requested = cost(width, height)
        val scale = sqrt((budget / 2).toDouble() / requested).coerceAtMost(1.0)
        return RasterSize((width * scale).toInt(), (height * scale).toInt())
    }

    companion object {
        fun budget(heap: Long) = minOf(heap / 6, 48L * 1024 * 1024)
        fun cost(width: Int, height: Int): Long {
            require(width > 0 && height > 0 && width.toLong() * height <= 16_000_000)
            return width.toLong() * height * 4
        }
    }
}
