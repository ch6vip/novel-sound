package com.fqapp.fqapp

import org.junit.Assert.*
import org.junit.Test

class NativeNarrationSystemRangesTest {
    @Test fun characterFrameAnchorsCanCompleteBeforeTheFile() {
        val ranges = NativeNarrationSystemRanges("甲，\uD801\uDC00乙")
        ranges.begin(16_000)
        ranges.accept(0, 1, 1600)
        ranges.accept(2, 4, 8000)
        assertNull(ranges.complete())
        ranges.accept(4, 5, 24000)
        assertArrayEquals(intArrayOf(100, 500, 1500), ranges.complete())
        assertNull(ranges.complete(1400))
    }

    @Test fun wordsKeepFrameAnchorsAndOnlyInterpolateBetweenThem() {
        val ranges = NativeNarrationSystemRanges("甲乙，丙丁。")
        ranges.begin(8000)
        ranges.accept(0, 2, 800)
        ranges.accept(3, 5, 12000)
        assertNull(ranges.complete())
        val speech = NativeNarrationSpeechWindow(3000, 80, 2700, emptyList())
        assertArrayEquals(intArrayOf(100, 800, 1500, 2100), ranges.complete(3000, speech))
        assertArrayEquals(intArrayOf(100, 800, 1500, 2250), ranges.complete(3000))
    }

    @Test fun missingMalformedAndConflictingCallbacksNeverSupplyMarks() {
        val invalid = listOf<(NativeNarrationSystemRanges) -> Unit>(
            { it.accept(0, 1, 0) }, // No format callback.
            { it.begin(8000); it.accept(1, 2, 0) }, // Missing first character.
            { it.begin(8000); it.accept(0, 1, -1) },
            { it.begin(8000); it.accept(0, 1, 0); it.accept(1, 2, 0) },
            { it.begin(8000); it.accept(0, 1, 0); it.accept(0, 2, 8000) },
            { it.begin(8000); it.begin(16000); it.accept(0, 2, 0) },
        )
        invalid.forEach { action ->
            val ranges = NativeNarrationSystemRanges("甲乙")
            action(ranges)
            assertNull(ranges.complete(2000))
        }
        val splitPair = NativeNarrationSystemRanges("甲\uD801\uDC00乙")
        splitPair.begin(8000); splitPair.accept(0, 2, 0)
        assertNull(splitPair.complete(2000))
        assertNull(NativeNarrationSystemRanges("甲乙").complete(2000))
    }
}
