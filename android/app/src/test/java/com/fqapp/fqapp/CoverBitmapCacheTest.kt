package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CoverBitmapCacheTest {
    @Test fun smallAndMediumCoversAreNotSubsampledOrEnlarged() {
        for ((w, h) in listOf(120 to 160, 300 to 400, 512 to 512)) {
            assertEquals(1, coverSampleSize(w, h))
            assertEquals(w to h, coverSize(w, h))
        }
        assertEquals(1, coverSampleSize(600, 800))
        assertEquals(384 to 512, coverSize(600, 800))
    }

    @Test fun largeAndWideCoversKeepTheirAspectWithinTheMediaBudget() {
        assertEquals(2, coverSampleSize(768, 1024))
        assertEquals(4, coverSampleSize(1800, 2400))
        assertEquals(512 to 288, coverSize(1920, 1080))
        assertEquals(512 to 512, coverSize(3000, 3000))
        assertEquals(1 to 512, coverSize(1, 4096))
    }

    @Test fun rejectsOversizedAndEmptyStreamsWithoutDependingOnHeaders() {
        assertNull(readCoverBytes(byteArrayOf().inputStream()))
        val payload = byteArrayOf(1, 2, 3)
        assertTrue(payload.contentEquals(readCoverBytes(payload.inputStream())))
        assertNull(readCoverBytes(ByteArray(4 * 1024 * 1024 + 1).inputStream()))
    }

    @Test fun fallbackIsOpaqueAndKeepsTheTitleRegionDark() {
        val pixels = defaultArtworkPixels(160)
        assertEquals(160 * 160, pixels.size)
        assertTrue(pixels.all { it ushr 24 == 255 })
        assertTrue(((pixels[0] ushr 16) and 255) < 60)
        assertTrue(((pixels[145 * 160 + 132] ushr 16) and 255) > 230)
    }

    @Test fun sameUrlSharesBothInFlightAndDecodedCover() {
        val cache = CoverBitmapCache<String>()
        val request = cache.select("a.jpg")!!
        assertNull(cache.select("a.jpg"))
        assertTrue(cache.accept(request, "bitmap-a"))
        assertNull(cache.select("a.jpg"))
        assertEquals("bitmap-a", cache.value)
        assertNull(cache.retry(request))
    }

    @Test fun retriesAreBoundedEvenWhenNotificationsKeepUpdating() {
        val cache = CoverBitmapCache<String>()
        val initial = cache.select("a.jpg")!!
        val first = cache.retry(initial)!!
        assertEquals(1_000L, first.delayMs)
        assertNull(cache.retry(initial))
        assertNull(cache.select("a.jpg"))
        val second = cache.retry(first)!!
        assertEquals(4_000L, second.delayMs)
        assertNull(cache.retry(second))
        assertTrue(cache.accept(second, null))
        assertNull(cache.value)
        repeat(100) { assertNull(cache.select("a.jpg")) }
    }

    @Test fun switchAwayAndBackDiscardsStaleCallbacksAndResetsRetryBudget() {
        val cache = CoverBitmapCache<String>()
        val stale = cache.retry(cache.select("a.jpg")!!)!!
        val other = cache.select("b.jpg")!!
        assertTrue(cache.accept(other, "bitmap-b"))
        val fresh = cache.select("a.jpg")!!
        assertNull(cache.value)
        assertFalse(cache.isCurrent(stale))
        assertFalse(cache.accept(stale, "stale"))
        assertNull(cache.retry(stale))
        val retry = cache.retry(fresh)!!
        assertEquals(1_000L, retry.delayMs)
        assertTrue(cache.accept(retry, "bitmap-a"))
        assertEquals("bitmap-a", cache.value)
    }

    @Test fun emptyUrlClearsTheCoverAndInvalidatesQueuedRetries() {
        val cache = CoverBitmapCache<String>()
        cache.accept(cache.select("a.jpg")!!, "bitmap")
        assertNull(cache.select(""))
        assertNull(cache.value)
        val retry = cache.retry(cache.select("b.jpg")!!)!!
        assertNull(cache.select(" "))
        assertFalse(cache.isCurrent(retry))
        assertFalse(cache.accept(retry, "bitmap-b"))
    }
}
