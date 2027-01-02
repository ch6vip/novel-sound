package com.fqapp.fqapp

import java.io.File
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationSpeechMarksTest {
    @Test fun completeMarksRemainUsableBeforeTheDecoderKnowsItsDuration() {
        val text = "甲，乙丙。"
        val starts = intArrayOf(100, 1400, 1900)
        val timing = NativeNarrationSpeechTiming.create(text, starts, 0)!!
        assertEquals(1400L, timing.positionMs(1))
        assertEquals(2, timing.offset(1800))
        assertEquals(1900L, timing.positionMs(3))
        assertNull(NativeNarrationSpeechTiming.create(text, starts, 1800))
        assertNull(NativeNarrationSpeechTiming.create(text, intArrayOf(100, 100, 300), 0))
        assertNull(NativeNarrationSpeechTiming.create(text, intArrayOf(100, 200, NativeNarrationSpeechMarks.MAX_TIME + 1), 0))
        assertNull(NativeNarrationSpeechTiming.create(text, null, 0,
            NativeNarrationSpeechWindow(1000, 100, 900, emptyList())))
    }

    @Test fun onlyCompleteValidatedMarkVersionsArePublishedAndResetRetiresThem() {
        val versions = mutableListOf<List<Int>?>()
        val marks = NativeNarrationSpeechMarks("甲乙") { versions.add(it?.toList()); it?.fill(0) }
        marks.accept(JSONObject("""{"chars":["甲"],"charStartTimesMs":[100]}"""))
        assertTrue(versions.isEmpty())
        marks.accept(JSONObject("""{"chars":["乙"],"charStartTimesMs":[1400]}"""))
        assertEquals(listOf(listOf(100, 1400)), versions)
        assertArrayEquals(intArrayOf(100, 1400), marks.complete())
        marks.reset()
        assertEquals(listOf(listOf(100, 1400), null), versions)
        marks.accept(JSONObject("""{"chars":["甲","乙"],"charStartTimesMs":[200,1800]}"""))
        assertEquals(listOf(listOf(100, 1400), null, listOf(200, 1800)), versions)
        marks.accept(JSONObject("""{"words":[{"word":"丙","start_ms":1900}]}"""))
        assertNull(versions.last())
        assertNull(marks.complete())
    }
    @Test fun pcmWindowsRetainLeadingSilencePauseAndTrailingSilence() {
        val meter = NativeNarrationSpeechMeter(8000, 1)
        repeat(100) { frame -> repeat(80) {
            meter.sample(if (frame in 10..39 || frame in 60..89) .2 else 0.0)
        } }
        val window = meter.finish()!!
        assertEquals(1000, window.durationMs)
        assertEquals(80, window.firstMs)
        assertEquals(920, window.lastMs)
        assertEquals(listOf(NativeNarrationPause(420, 580)), window.pauses)
        val text = "甲乙，丙丁。"
        assertArrayEquals(intArrayOf(80, 250, 580, 750),
            window.align(text, NativeNarrationSpeechMarks.spokenOffsets(text)))
        val timing = NativeNarrationSpeechTiming.create(text, null, 2000, window)!!
        assertEquals(-1, timing.offset(159))
        assertEquals(1, timing.offset(1000))
        assertEquals(3, timing.offset(1160))
        assertEquals(1160L, timing.positionMs(2))
        assertEquals(840L, timing.pagePositionMs(2))
        assertEquals(840L, timing.pagePositionMs(3))
        assertEquals(1500L, timing.pagePositionMs(4))
        val rounded = NativeNarrationSpeechTiming.create(text, null, 1001, window)!!
        assertEquals(251L, rounded.positionMs(1))
        assertEquals(1, rounded.offset(251))
        assertEquals(421L, rounded.pagePositionMs(3))
        val provider = NativeNarrationSpeechTiming.create(text, intArrayOf(100, 200, 300, 400), 2000, window)!!
        assertEquals(200L, provider.positionMs(1))
        assertEquals(300L, provider.pagePositionMs(3))
    }
    @Test fun pageFallbackCountsSpokenCodePointsAndActualPausesUseMediaTime() {
        val text = "甲   ，\uD801\uDC00 乙。"
        assertEquals(1000L, NativeNarrationSpeechTiming.estimatePagePositionMs(text, 5, 3000))
        assertEquals(2000L, NativeNarrationSpeechTiming.estimatePagePositionMs(text, 8, 3000))
        assertEquals(3000L, NativeNarrationSpeechTiming.estimatePagePositionMs(text, text.length, 3000))
        assertEquals(0L, NativeNarrationSpeechTiming.estimatePagePositionMs(" ，。", 2, 3000))
        val window = NativeNarrationSpeechWindow(1000, 80, 920, listOf(NativeNarrationPause(420, 580)))
        val timing = NativeNarrationSpeechTiming.create("甲乙，丙丁", intArrayOf(160, 500, 1160, 1500), 2000, window)!!
        assertEquals(1160L, timing.positionMs(3))
        assertEquals(840L, timing.pagePositionMs(3))
        assertEquals(1160L, NativeNarrationSpeechTiming.create("甲乙，丙丁", intArrayOf(160, 500, 1160, 1500), 0, window)!!.pagePositionMs(3))
        assertEquals(1800L, NativeNarrationSpeechTiming.create("甲乙，丙丁", intArrayOf(100, 300, 1800, 2000), 3000, window)!!.pagePositionMs(3))
    }
    @Test fun silentIncompleteAndOversizedPcmHaveNoTrustworthyWindow() {
        val silent = NativeNarrationSpeechMeter(8000, 1)
        repeat(8000) { silent.sample(0.0) }
        assertNull(silent.finish())
        val short = NativeNarrationSpeechMeter(8000, 1)
        repeat(400) { short.sample(.2) }
        assertNull(short.finish())
        val huge = NativeNarrationSpeechMeter(8000, 1)
        repeat(8000 * 120) { huge.sample(.2) }
        assertNull(huge.finish())
    }
    @Test fun wordTimingKeepsInterWordSilenceAndUtf16Offsets() {
        val marks = NativeNarrationSpeechMarks("你好，世界。")
        marks.accept(JSONObject("""{"metadata":{"words":[{"word":"你好","start":0.1,"end":0.5},{"word":"世界","start":1.5,"end":2.1}]}}"""))
        assertArrayEquals(intArrayOf(100, 300, 1500, 1800), marks.complete())
        val timing = NativeNarrationSpeechTiming.create("你好，世界。", marks.complete(), 3000)!!
        assertEquals(-1, timing.offset(99))
        assertEquals(1, timing.offset(1000))
        assertEquals(3, timing.offset(1500))
        assertEquals(1500L, timing.positionMs(2))
        assertEquals(1800L, timing.positionMs(6))
    }
    @Test fun incrementalAlignmentMapsBackToOriginalWhitespaceAndSupplementaryLetters() {
        val text = "甲 \uD801\uDC00 乙"
        val marks = NativeNarrationSpeechMarks(text)
        marks.accept(JSONObject("""{"alignment":{"characters":["甲"," "],"character_start_times_seconds":[0.1,0.2]}}"""))
        marks.accept(JSONObject("""{"chars":["\uD801\uDC00"," ","乙"],"charStartTimesMs":[300,400,500]}"""))
        assertArrayEquals(intArrayOf(100, 300, 500), marks.complete())
        val timing = NativeNarrationSpeechTiming.create(" 甲\r\n\t\uD801\uDC00  乙 ", marks.complete(), 1000)!!
        assertEquals(5, timing.offset(300))
        assertEquals(9, timing.offset(500))
        assertEquals(500L, timing.positionMs(6))
    }
    @Test fun badMetadataIsOptionalAndResetAllowsAFreshAttempt() {
        for (payload in listOf(
            """{"words":[{"word":"甲","start_ms":0}]}""",
            """{"words":[{"word":"甲丙","start_ms":0,"end_ms":100}]}""",
            """{"words":[{"word":"甲乙","start_ms":0}]}""",
            """{"words":[{"word":"甲乙","start_ms":0,"end_ms":0.1}]}""",
            """{"chars":["甲","乙"],"charStartTimesMs":[0,0]}""",
        )) {
            val marks = NativeNarrationSpeechMarks("甲乙")
            marks.accept(JSONObject(payload)); assertNull(marks.complete())
            marks.reset()
            marks.accept(JSONObject("""{"words":[{"word":"甲乙","start_ms":100,"end_ms":900}]}"""))
            assertArrayEquals(intArrayOf(100, 500), marks.complete())
        }
        assertNull(NativeNarrationSpeechTiming.create("甲乙", intArrayOf(100, 200), 200))
        assertNull(NativeNarrationSpeechTiming.create("甲", intArrayOf(100, 200), 1000))
    }
    @Test fun timingSidecarIsPairedWithAudioAndContainsNoText() {
        val audio = File.createTempFile("narration-marks-", ".mp3")
        try {
            audio.writeBytes(byteArrayOf(73, 68, 51, 4))
            NativeNarrationSpeechMarks.publish(audio, intArrayOf(100, 900))
            val sidecar = NativeNarrationSpeechMarks.sidecar(audio)
            assertEquals(48L, sidecar.length())
            assertArrayEquals(intArrayOf(100, 900), NativeNarrationSpeechMarks.read(audio))
            audio.appendBytes(byteArrayOf(1))
            assertNull(NativeNarrationSpeechMarks.read(audio))
            sidecar.writeBytes(byteArrayOf(1, 2))
            assertNull(NativeNarrationSpeechMarks.read(audio))
            NativeNarrationSpeechMarks.publish(audio, null)
            assertFalse(sidecar.exists())
        } finally { NativeNarrationSpeechMarks.sidecar(audio).delete(); audio.delete() }
    }
}
