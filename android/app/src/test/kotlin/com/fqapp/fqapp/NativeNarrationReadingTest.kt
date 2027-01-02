package com.fqapp.fqapp

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationReadingTest {
    private class Fixture(val content: List<NativeNarrationQueue.Chapter>) {
        data class Pending(val delay: Long, val run: () -> Unit, var cancelled: Boolean = false)
        val timers = mutableListOf<Pending>()
        val requests = mutableListOf<String>()
        val file = File.createTempFile("native-reading-", ".wav").apply { deleteOnExit(); writeBytes(ByteArray(64)) }
        var ended: () -> Unit = {}
        var position = 0L
        var mediaDuration = 1000L
        var starts = 0
        var useMarks = true
        var marksBeforeComplete = false
        var speechStarts: IntArray? = null
        var speechWindow: NativeNarrationSpeechWindow? = null
        var waitForComplete = false
        var completeRequests = 0
        var completeCancelled = 0
        var completeCallback: ((File?, String?) -> Unit)? = null
        val player = object : NativeNarrationQueue.Player {
            override val positionMs get() = position
            override val durationMs get() = mediaDuration
            override fun play(file: File, positionMs: Long, ready: () -> Unit,
                ended: () -> Unit, failed: (String) -> Unit) {
                starts++; position = positionMs; this@Fixture.ended = ended; ready()
            }
            override fun stop() {}
            override fun close() {}
        }
        val audio = object : NativeNarrationQueue.Audio {
            override fun obtain(clip: NativeNarrationQueue.Clip, done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
                requests.add(clip.key); done(file, null)
                return NativeNarrationQueue.Cancel {}
            }
            override fun retain(keys: Set<String>) {}
            override fun awaitComplete(file: File, done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
                completeRequests++
                if (waitForComplete) completeCallback = done else done(file, null)
                return NativeNarrationQueue.Cancel {
                    if (completeCallback === done) {
                        completeCallback = null
                        completeCancelled++
                    }
                }
            }
            override fun timing(clip: NativeNarrationQueue.Clip, text: String, durationMs: Long) =
                if (useMarks && (!waitForComplete || marksBeforeComplete)) NativeNarrationSpeechTiming.create(text,
                    speechStarts ?: IntArray(NativeNarrationSpeechMarks.spokenOffsets(text).size) { it * 100 }, durationMs, speechWindow)
                    else NativeNarrationSpeechTiming.create(text, null, durationMs, speechWindow)
            override fun close() {}
        }
        val queue = NativeNarrationQueue(content.size, content::get, audio, player, { delay, run ->
            val pending = Pending(delay, run); timers.add(pending)
            NativeNarrationQueue.Cancel { pending.cancelled = true }
        }, {})
        fun runTimer(delay: Long) {
            val pending = timers.first { !it.cancelled && it.delay == delay }
            pending.cancelled = true; pending.run()
        }
        fun runBoundary() {
            val pending = timers.first { !it.cancelled && it.delay in 1..40 }
            pending.cancelled = true; pending.run()
        }
        fun finishAudio() {
            waitForComplete = false
            val callback = checkNotNull(completeCallback)
            completeCallback = null
            callback(file, null)
        }
        fun publishTiming() {
            marksBeforeComplete = true
            val callback = checkNotNull(completeCallback)
            completeCallback = null
            callback(file, null)
        }
    }

    private fun chapter(id: String, pages: List<IntRange> = emptyList()) =
        NativeNarrationQueue.Chapter(id, "标题", "标题\n甲乙丙丁戊己庚辛", listOf(
            NativeNarrationQueue.Clip("$id-title", 0, 3, "{}"),
            NativeNarrationQueue.Clip("$id-body", 3, 11, "{}")), titleEnd = 3, pageRanges = pages)

    @Test fun titleSkippingAppliesOnOpenAndEveryAutomaticChapter() {
        val f = Fixture(listOf(chapter("a"), chapter("b")))
        f.queue.updateReadingOptions(readByPage = false, skipChapterTitle = true)
        f.queue.open(0)
        assertEquals(1, f.queue.state().clip)
        assertTrue(f.requests.none { it.endsWith("title") })
        f.ended()
        assertEquals(1, f.queue.state().chapter)
        assertEquals(1, f.queue.state().clip)
        assertTrue(f.requests.none { it.endsWith("title") })
        f.queue.close()
    }

    @Test fun liveTitleToggleSkipsPausedTitleWithoutStartingPlayback() {
        val f = Fixture(listOf(chapter("a")))
        f.queue.open(0, autoplay = false)
        f.queue.updateReadingOptions(readByPage = false, skipChapterTitle = true)
        assertEquals(1, f.queue.state().clip)
        assertFalse(f.queue.state().wantPlay)
        assertEquals(0, f.starts)
        f.queue.resume()
        assertEquals(1, f.starts)
        assertEquals("a-body", f.requests.first())
        f.queue.close()
    }

    @Test fun pageBoundaryBetweenClipsHas180msPauseAndPreservesPlayIntent() {
        val f = Fixture(listOf(chapter("a", listOf(0 until 3, 3 until 11))))
        f.queue.updateReadingOptions(readByPage = true, skipChapterTitle = false)
        f.queue.open(0)
        f.ended()
        assertTrue(f.queue.state().wantPlay)
        assertFalse(f.queue.state().playing)
        assertEquals(1, f.starts)
        f.runTimer(180)
        assertEquals(2, f.starts)
        assertEquals(1, f.queue.state().clip)
        f.queue.close()
    }

    @Test fun titleToggleChoosesTheCorrespondingRealLayoutInFutureChapters() {
        val chapter = chapter("a").copy(pageRangesWithTitle = listOf(0 until 3, 3 until 11),
            pageRangesWithoutTitle = listOf(3 until 7, 7 until 11))
        val f = Fixture(listOf(chapter))
        f.queue.updateReadingOptions(true, false)
        f.queue.open(0, autoplay = false)
        assertEquals(listOf(0 until 3, 3 until 11), f.queue.currentPageRanges())
        f.queue.updateReadingOptions(true, true)
        assertEquals(listOf(3 until 7, 7 until 11), f.queue.currentPageRanges())
        f.queue.close()
    }

    @Test fun liveReflowPausesInsideSameAudioAndContinuesAtTheSameMilliseconds() {
        val f = Fixture(listOf(chapter("a")))
        f.queue.open(0, clip = 1)
        f.position = 100
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.position = 400
        f.runBoundary()
        assertTrue(f.queue.state().wantPlay)
        assertFalse(f.queue.state().playing)
        assertEquals(400L, f.queue.state().positionMs)
        val obtains = f.requests.size
        f.runTimer(180)
        assertEquals(2, f.starts)
        assertEquals(400L, f.position)
        assertEquals(obtains, f.requests.size)
        assertTrue(f.queue.state().playing)
        f.queue.close()
    }

    @Test fun missingMarksUseMeasuredAudioDurationWithoutInventingPageCoordinates() {
        val f = Fixture(listOf(chapter("a")))
        f.useMarks = false
        f.queue.open(0, clip = 1)
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.position = 500
        f.runBoundary()
        assertFalse(f.queue.state().playing)
        assertEquals(500L, f.queue.state().positionMs)
        f.queue.close()
    }

    @Test fun measuredSilencePausesBeforeTheNextPageAndIsNotRepeatedAfterResume() {
        val text = "甲乙，丙丁"
        val f = Fixture(listOf(NativeNarrationQueue.Chapter("silence", "", text,
            listOf(NativeNarrationQueue.Clip("silence-clip", 0, text.length, "{}")))))
        f.useMarks = false; f.mediaDuration = 2000
        f.speechWindow = NativeNarrationSpeechWindow(1000, 80, 920, listOf(NativeNarrationPause(420, 580)))
        f.queue.updateReadingOptions(true, false, "silence", listOf(0 until 3, 3 until text.length))
        f.queue.open(0)
        f.position = 820; f.runBoundary()
        assertTrue(f.queue.state().playing)
        f.position = 840; f.runBoundary()
        assertFalse(f.queue.state().playing)
        assertEquals(840L, f.queue.state().positionMs)
        f.runTimer(180)
        assertTrue(f.queue.state().playing)
        assertEquals(840L, f.position)
        assertFalse(f.timers.any { !it.cancelled && it.delay in 1..40 })
        assertEquals(1, f.requests.size)
        f.queue.close()
    }

    @Test fun durationOnlyPagesCountSpeechInsteadOfWhitespaceOrUtf16Width() {
        val text = "甲   ，\uD801\uDC00 乙"
        val f = Fixture(listOf(NativeNarrationQueue.Chapter("spaced", "", text,
            listOf(NativeNarrationQueue.Clip("spaced-clip", 0, text.length, "{}")))))
        f.useMarks = false; f.mediaDuration = 3000
        f.queue.updateReadingOptions(true, false, "spaced", listOf(0 until 5, 5 until text.length))
        f.queue.open(0)
        f.position = 999; f.runBoundary()
        assertTrue(f.queue.state().playing)
        f.position = 1000; f.runBoundary()
        assertFalse(f.queue.state().playing)
        assertEquals(1000L, f.queue.state().positionMs)
        f.queue.close()
    }

    @Test fun growingAudioArmsPagePausesWhenItsDurationBecomesAvailable() {
        val f = Fixture(listOf(chapter("a")))
        f.useMarks = false
        f.mediaDuration = 0
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1)
        f.runBoundary()
        assertTrue(f.queue.state().playing)
        assertEquals(1, f.starts)
        f.mediaDuration = 1000
        f.position = 100
        f.runBoundary()
        f.position = 500
        f.runBoundary()
        assertFalse(f.queue.state().playing)
        assertEquals(500L, f.queue.state().positionMs)
        val obtains = f.requests.size
        f.runTimer(180)
        assertTrue(f.queue.state().playing)
        assertEquals(500L, f.position)
        assertEquals(obtains, f.requests.size)
        f.queue.close()
    }

    @Test fun completeMarksPauseAnUnknownDurationStreamAtTheExactPageTime() {
        val f = Fixture(listOf(chapter("a")))
        f.waitForComplete = true; f.marksBeforeComplete = true; f.mediaDuration = 0
        f.speechStarts = intArrayOf(100, 200, 300, 400, 1800, 1900, 2000, 2100)
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1)
        assertEquals(1, f.starts)
        assertEquals(0, f.completeRequests)
        f.position = 500; f.runBoundary()
        assertTrue(f.queue.state().playing)
        assertEquals(6, f.queue.currentTextOffset())
        f.position = 1800; f.runBoundary()
        assertFalse(f.queue.state().playing)
        assertTrue(f.queue.state().wantPlay)
        assertEquals(1800L, f.queue.state().positionMs)
        val obtains = f.requests.size
        f.runTimer(180)
        assertTrue(f.queue.state().playing)
        assertEquals(1800L, f.position)
        assertEquals(obtains, f.requests.size)
        assertEquals(0, f.completeRequests)
        f.queue.close()
    }

    @Test fun marksArrivingDuringPagePreparationStartPlaybackBeforeTheFinalFile() {
        val f = Fixture(listOf(chapter("a")))
        f.waitForComplete = true; f.mediaDuration = 0
        f.speechStarts = intArrayOf(100, 200, 300, 400, 1800, 1900, 2000, 2100)
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1)
        assertTrue(f.queue.state().loading)
        assertEquals(0, f.starts)
        assertEquals(1, f.completeRequests)
        f.publishTiming()
        assertTrue(f.waitForComplete)
        assertTrue(f.queue.state().playing)
        assertEquals(1, f.starts)
        f.position = 1800; f.runBoundary()
        assertFalse(f.queue.state().playing)
        assertEquals(1800L, f.queue.state().positionMs)
        f.queue.close()
    }

    @Test fun liveReflowUsesAvailableMarksWithoutReopeningTheGrowingDecoder() {
        val f = Fixture(listOf(chapter("a")))
        f.waitForComplete = true; f.marksBeforeComplete = true; f.mediaDuration = 0
        f.speechStarts = intArrayOf(100, 200, 300, 400, 1800, 1900, 2000, 2100)
        f.queue.open(0, clip = 1)
        f.position = 500
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        assertEquals(1, f.starts)
        assertEquals(0, f.completeRequests)
        assertTrue(f.queue.state().playing)
        f.position = 1800; f.runBoundary()
        assertFalse(f.queue.state().playing)
        f.queue.close()
    }

    @Test fun aRetiredMarkVersionCannotPauseAtItsOldPageTime() {
        val f = Fixture(listOf(chapter("a")))
        f.mediaDuration = 0
        f.speechStarts = intArrayOf(100, 200, 300, 400, 1800, 1900, 2000, 2100)
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1)
        f.useMarks = false
        f.position = 1800; f.runBoundary()
        assertTrue(f.queue.state().playing)
        f.speechStarts = intArrayOf(100, 200, 300, 400, 2200, 2300, 2400, 2500)
        f.useMarks = true
        f.runBoundary()
        assertTrue(f.queue.state().playing)
        f.position = 2200; f.runBoundary()
        assertFalse(f.queue.state().playing)
        assertEquals(2200L, f.queue.state().positionMs)
        f.queue.close()
    }

    @Test fun closingTheQueueCancelsPageTimingAndIgnoresALateMarkCallback() {
        val f = Fixture(listOf(chapter("a")))
        f.waitForComplete = true; f.mediaDuration = 0
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1)
        val stale = checkNotNull(f.completeCallback)
        f.queue.close()
        assertEquals(1, f.completeCancelled)
        f.marksBeforeComplete = true
        stale(f.file, null)
        assertEquals(0, f.starts)
        assertFalse(f.queue.state().wantPlay)
    }

    @Test fun manualPauseCancelsWaitingForGrowingAudioDuration() {
        val f = Fixture(listOf(chapter("a")))
        f.useMarks = false
        f.mediaDuration = 0
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1)
        val stale = f.timers.first { !it.cancelled && it.delay == 40L }
        f.queue.pause()
        assertTrue(stale.cancelled)
        val count = f.timers.size
        f.mediaDuration = 1000
        stale.run()
        assertEquals(count, f.timers.size)
        assertFalse(f.queue.state().wantPlay)
        assertEquals(1, f.starts)
        f.queue.close()
    }

    @Test fun knownInternalPagesWaitForTheFinalFileBeforeStarting() {
        val f = Fixture(listOf(chapter("a")))
        f.waitForComplete = true
        f.mediaDuration = 0
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1, positionMs = 100)
        // A cold cache discards an unrelated restored media position.
        assertEquals(0, f.starts)
        assertEquals(1, f.completeRequests)
        assertTrue(f.queue.state().loading)
        assertTrue(f.queue.state().wantPlay)
        f.mediaDuration = 1000
        f.finishAudio()
        assertEquals(1, f.starts)
        assertTrue(f.queue.state().playing)
        f.position = 400
        f.runBoundary()
        assertFalse(f.queue.state().playing)
        f.runTimer(180)
        assertEquals(400L, f.position)
        assertTrue(f.queue.state().playing)
        f.queue.close()
    }

    @Test fun ordinaryAndAlreadySplitPageClipsKeepImmediateStreamingPlayback() {
        val f = Fixture(listOf(chapter("a", listOf(0 until 3, 3 until 11))))
        f.waitForComplete = true
        f.mediaDuration = 0
        f.queue.updateReadingOptions(true, false)
        f.queue.open(0)
        assertEquals(1, f.starts)
        assertEquals(0, f.completeRequests)
        f.ended()
        f.runTimer(180)
        assertEquals(2, f.starts)
        assertEquals(0, f.completeRequests)
        f.queue.updateReadingOptions(false, false)
        f.queue.close()
    }

    @Test fun disablingPagesReleasesTheWaitAndStartsTheRetainedGrowingFile() {
        val f = Fixture(listOf(chapter("a")))
        f.waitForComplete = true
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1)
        val stale = checkNotNull(f.completeCallback)
        f.queue.updateReadingOptions(false, false)
        assertEquals(1, f.completeCancelled)
        assertEquals(1, f.starts)
        assertTrue(f.queue.state().playing)
        stale(f.file, null)
        assertEquals(1, f.starts)
        f.queue.close()
    }

    @Test fun livePagesWaitWithoutRewindingAnAlreadyPlayingGrowingClip() {
        val f = Fixture(listOf(chapter("a")))
        f.waitForComplete = true
        f.mediaDuration = 0
        f.queue.open(0, clip = 1)
        f.position = 550
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 9, 9 until 11))
        assertEquals(1, f.starts)
        assertTrue(f.queue.state().loading)
        assertEquals(550L, f.queue.state().positionMs)
        f.mediaDuration = 1000
        f.finishAudio()
        assertEquals(2, f.starts)
        assertEquals(550L, f.position)
        f.position = 600
        f.runBoundary()
        assertFalse(f.queue.state().playing)
        assertEquals(600L, f.queue.state().positionMs)
        f.queue.close()
    }

    @Test fun manualPauseFencesACompleteFileWaitAndItsLateCallback() {
        val f = Fixture(listOf(chapter("a")))
        f.waitForComplete = true
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1)
        val stale = checkNotNull(f.completeCallback)
        f.queue.pause()
        assertEquals(1, f.completeCancelled)
        stale(f.file, null)
        assertEquals(0, f.starts)
        assertFalse(f.queue.state().wantPlay)
        f.queue.resume()
        assertEquals(2, f.completeRequests)
        f.finishAudio()
        assertTrue(f.queue.state().playing)
        assertEquals(1, f.starts)
        f.queue.close()
    }

    @Test fun finalFileFailureStopsPagePreparationAndReportsTheError() {
        val f = Fixture(listOf(chapter("a")))
        f.waitForComplete = true
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.queue.open(0, clip = 1)
        checkNotNull(f.completeCallback)(null, "final file failed")
        assertFalse(f.queue.state().wantPlay)
        assertFalse(f.queue.state().loading)
        assertEquals("final file failed", f.queue.state().error)
        assertEquals(0, f.starts)
        f.queue.close()
    }

    @Test fun manualPauseFencesBothPageTimersAndNoPageListeningStaysContinuous() {
        val f = Fixture(listOf(chapter("a")))
        f.queue.updateReadingOptions(true, false)
        f.queue.open(0, clip = 1)
        assertTrue(f.timers.none { !it.cancelled && it.delay < 1000 })
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        val stale = f.timers.first { !it.cancelled && it.delay in 1..40 }
        f.queue.pause()
        f.position = 400; stale.run()
        assertFalse(f.queue.state().wantPlay)
        assertEquals(1, f.starts)
        f.queue.close()
    }

    @Test fun disablingPagesCancelsAWaitingPauseAndContinuesImmediately() {
        val f = Fixture(listOf(chapter("a")))
        f.queue.open(0, clip = 1)
        f.queue.updateReadingOptions(true, false, "a", listOf(3 until 7, 7 until 11))
        f.position = 400; f.runBoundary()
        val stale = f.timers.first { !it.cancelled && it.delay == 180L }
        f.queue.updateReadingOptions(false, false)
        assertTrue(stale.cancelled)
        assertTrue(f.queue.state().playing)
        assertEquals(2, f.starts)
        stale.run()
        assertEquals(2, f.starts)
        f.queue.close()
    }

    @Test fun persistedOptionsKeepRealPagesAndRejectInvalidCoordinates() {
        val options = NativeNarrationOptions(readByPage = true, skipChapterTitle = true,
            pageChapterId = "a", pageRanges = listOf(3 until 7, 7 until 11))
        assertEquals(options, NativeNarrationOptions.fromJson(JSONObject(options.toJson().toString())))
        assertFalse(NativeNarrationOptions.fromJson(null).readByPage)
        val invalid = JSONArray().put(JSONObject().put("start", 7).put("end", 3))
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationOptions.parsePages(invalid, 11) }
    }
}
