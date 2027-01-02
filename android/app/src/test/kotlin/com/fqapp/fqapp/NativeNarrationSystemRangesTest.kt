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

    @Test fun multiCharacterRangesExcludeSilenceWithoutMovingTheirFrameAnchors() {
        val ranges = NativeNarrationSystemRanges("甲乙丙丁戊己")
        ranges.begin(8000)
        ranges.accept(0, 3, 800)
        ranges.accept(3, 6, 16000)
        val speech = NativeNarrationSpeechWindow(5000, 80, 4500, listOf(
            NativeNarrationPause(700, 1300), NativeNarrationPause(2500, 3500)))
        assertArrayEquals(intArrayOf(100, 533, 1566, 2000, 3500, 4000), ranges.complete(5000, speech))
    }

    @Test fun silenceAtAnEstimatedStartIsSkippedAndOverlappingPausesAreMerged() {
        val ranges = NativeNarrationSystemRanges("甲乙丙丁")
        ranges.begin(8000); ranges.accept(0, 4, 800)
        val speech = NativeNarrationSpeechWindow(3000, 80, 2700, listOf(
            NativeNarrationPause(500, 1000), NativeNarrationPause(900, 1500)))
        assertArrayEquals(intArrayOf(100, 1500, 1900, 2300), ranges.complete(3000, speech))
    }

    @Test fun pausesCrossingRangeAnchorsAreClippedToEachRange() {
        val ranges = NativeNarrationSystemRanges("甲乙丙丁")
        ranges.begin(8000); ranges.accept(0, 2, 800); ranges.accept(2, 4, 16000)
        val speech = NativeNarrationSpeechWindow(5000, 80, 4500, listOf(NativeNarrationPause(1500, 2500)))
        assertArrayEquals(intArrayOf(100, 800, 2000, 3500), ranges.complete(5000, speech))
    }

    @Test fun fractionalRateEnergyBinsHaveNoCumulativeRoundingDrift() {
        for (rate in listOf(11025, 22050, 44100)) for (channels in listOf(1, 2)) {
            val meter = NativeNarrationSpeechMeter(rate, channels)
            repeat(rate * 10 * channels) { meter.sample(if (it % channels == 0) .25 else -.25) }
            val speech = meter.finish()!!
            assertEquals("$rate Hz / $channels channels", 10000, speech.durationMs)
            assertEquals(0, speech.firstMs)
            assertEquals(10000, speech.lastMs)
            assertTrue(speech.pauses.isEmpty())
        }
    }

    @Test fun finalPartialEnergyBinUsesOnlyCompleteChannelFrames() {
        val meter = NativeNarrationSpeechMeter(11025, 2)
        repeat((11025 + 55) * 2 + 1) { meter.sample(.25) }
        val speech = meter.finish()!!
        assertEquals(1004, speech.durationMs)
        assertEquals(1004, speech.lastMs)
    }
}
