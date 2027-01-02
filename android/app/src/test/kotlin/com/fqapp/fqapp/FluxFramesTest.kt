package com.fqapp.fqapp

import org.junit.Assert.*
import org.junit.Test

class FluxFramesTest {
    @Test fun warmingDoesNotNavigateAndReflowNeverUsesOldPixels() {
        val pages = List(4) { Any() }
        val cache = FluxFrames<Any, String>(30)
        cache.display(pages[0], 10) { "first" }
        cache.warm(pages[1], 10) { "second" }
        cache.warm(pages[1], 10) { error("duplicate") }
        assertEquals("first", cache.visible)
        assertEquals("second", cache.display(pages[1], 10) { error("miss") })
        assertEquals("first", cache.display(pages[0], 10) { error("miss") })
        cache.invalidate()
        assertEquals(1, cache.size)
        assertEquals("first", cache.visible)
        assertEquals("new", cache.display(pages[0], 10) { "new" })
        assertEquals(2, cache.hits)
    }

    @Test fun failedPaintKeepsLastFrameAndPressureDropsOnlyNeighbors() {
        val pages = List(4) { Any() }
        val cache = FluxFrames<Any, Int>(30)
        cache.display(pages[0], 10) { 0 }
        cache.warm(pages[1], 10) { 1 }
        cache.warm(pages[2], 10) { 2 }
        cache.warm(pages[3], 10) { error("fourth bitmap") }
        assertEquals(30L, cache.bytes)
        cache.retain(emptyList())
        assertEquals(10L, cache.bytes)
        assertThrows(OutOfMemoryError::class.java) {
            cache.display(pages[2], 10) { throw OutOfMemoryError() }
        }
        assertEquals(0, cache.visible)
        cache.warm(pages[2], 21) { error("over budget") }
        assertThrows(IllegalArgumentException::class.java) {
            cache.display(pages[2], 21) { error("over budget") }
        }
        cache.clear()
        assertEquals(0L, cache.bytes)
        assertNull(cache.visible)
    }

    @Test fun longChapterAndRapidReversalsStayWithinBudget() {
        val cost = FluxFrames.cost(1080, 1920)
        val pages = List(1000) { Any() }
        for (heapMiB in listOf(96, 128, 256, 512)) {
            val cache = FluxFrames<Any, Int>(FluxFrames.budget(heapMiB * 1024L * 1024))
            var peak = 0L
            var draws = 0
            for (i in pages.indices) {
                val next = (i + 1) % pages.size
                val current = pages[i]
                fun display(index: Int) {
                    assertEquals(index, cache.display(pages[index], cost) { draws++; index })
                }
                display(i)
                cache.retain(listOf(pages[next]))
                cache.warm(pages[next], cost) { draws++; next }
                display(next)
                display(i)
                cache.warm(current, cost) { error("already visible") }
                peak = maxOf(peak, cache.bytes)
                assertTrue(cache.size <= 3 && peak <= cache.budget)
            }
            println("heapMiB=$heapMiB turns=3000 draws=$draws hits=${cache.hits} peakBytes=$peak")
            assertEquals(1001, draws)
            assertEquals(2999, cache.hits)
        }
    }

    @Test fun pressureDoesNotRefillNeighborsOnLaterTurns() {
        val frames = FluxFrames<Any, Int>(30)
        val pages = List(6) { Any() }
        frames.display(pages[0], 10) { 0 }
        frames.warm(pages[1], 10) { 1 }
        frames.trim(lowMemory = false)
        assertEquals(1, frames.size)
        frames.warm(pages[1], 10) { 1 }
        assertEquals(2, frames.size)
        frames.trim(lowMemory = true)
        for (index in 1..4) {
            frames.display(pages[index], 10) { index }
            frames.warm(pages[index + 1], 10) { error("unexpected warmup") }
            assertEquals(index, frames.visible)
            assertEquals(10L, frames.bytes)
        }
    }

    @Test fun twoLargePagesFitEvenWhenOneNativeResolutionPageExceedsHalfTheBudget() {
        val cache = FluxFrames<Any, Int>(FluxFrames.budget(96L * 1024 * 1024))
        assertTrue(FluxFrames.cost(1440, 2560) > cache.budget / 2)
        val size = cache.rasterSize(1440, 2560)
        assertTrue(size.bytes * 2 <= cache.budget)
        assertEquals(1440.0 / 2560, size.width.toDouble() / size.height, 0.001)
        val pages = List(3) { Any() }
        for (i in pages.indices) {
            cache.display(pages[i], size.bytes) { i }
            assertEquals(i, cache.visible)
            assertTrue(cache.bytes <= cache.budget)
        }
        assertEquals(FluxFrames.RasterSize(1080, 1920), cache.rasterSize(1080, 1920))
    }

    @Test fun rejectsInvalidViewportBeforeAllocation() {
        assertThrows(IllegalArgumentException::class.java) { FluxFrames.cost(-1, -1) }
        assertThrows(IllegalArgumentException::class.java) { FluxFrames.cost(Int.MAX_VALUE, Int.MAX_VALUE) }
        assertEquals(48L * 1024 * 1024, FluxFrames.budget(Long.MAX_VALUE))
    }
}
