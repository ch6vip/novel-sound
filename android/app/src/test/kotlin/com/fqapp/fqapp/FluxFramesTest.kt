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

    @Test fun rejectsInvalidViewportBeforeAllocation() {
        assertThrows(IllegalArgumentException::class.java) { FluxFrames.cost(-1, -1) }
        assertThrows(IllegalArgumentException::class.java) { FluxFrames.cost(Int.MAX_VALUE, Int.MAX_VALUE) }
        assertEquals(48L * 1024 * 1024, FluxFrames.budget(Long.MAX_VALUE))
    }
}
