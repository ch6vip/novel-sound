package com.fqapp.fqapp

import java.io.File
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationQueueTest {
    @Test fun pauseDoesNotConsumeTheFinalBoardOrAcceptALateReply() {
        val audio = Audio(); val player = Player()
        val timers = mutableListOf<() -> Unit>()
        val later: (Long, () -> Unit) -> NativeNarrationQueue.Cancel = { _, callback ->
            timers.add(callback)
            NativeNarrationQueue.Cancel {}
        }
        var actor = false
        val queue = NativeNarrationQueue(1, { NativeNarrationQueue.Chapter("0", "", "正文",
            listOf(NativeNarrationQueue.Clip(if (actor) "actor" else "fallback", 0, 2, "{}")))
        }, audio, player, later, {})
        val jobs = NativeNarrationBoards(1, { true }, { _, _ -> actor = true; true }, later)
        queue.boards = jobs
        queue.open(0)
        val timeout = timers.last()
        queue.pause()
        assertFalse(jobs.complete)
        assertTrue(jobs.pending(0))
        queue.resume()
        timeout()
        assertEquals(2, jobs.snapshot()["boardToken"])
        assertFalse(jobs.finish(0, 1, "ready"))
        assertTrue(audio.requests.isEmpty())
        assertTrue(jobs.finish(0, 2, "ready"))
        assertEquals("actor", audio.requests.single().key)
        assertTrue(jobs.complete)
        queue.close()
    }

    @Test fun revocationResumesFallbackOnceAndRetiresLaterChapters() {
        val jobs = NativeNarrationBoards(3, { true }, { _, _ -> error("late commit") }) { _, _ ->
            NativeNarrationQueue.Cancel {}
        }
        var resumes = 0
        assertTrue(jobs.request(0) { assertFalse(it); resumes++ })
        jobs.revoke()
        jobs.revoke()
        assertEquals(1, resumes)
        assertTrue(jobs.complete)
        assertFalse(jobs.finish(0, 1, "ready"))
        assertFalse(jobs.request(1))
    }

    @Test fun boardPrefetchPromotesWithoutDuplicateRequestsOrStaleAudio() {
        val audio = Audio(); val player = Player()
        val processed = mutableSetOf<Int>()
        val later: (Long, () -> Unit) -> NativeNarrationQueue.Cancel = { _, _ -> NativeNarrationQueue.Cancel {} }
        val queue = NativeNarrationQueue(3, { i ->
            val voice = if (i in processed) "actor" else "fallback"
            NativeNarrationQueue.Chapter("$i", "", "正文", listOf(
                NativeNarrationQueue.Clip("$voice-$i", 0, 2, "{}")))
        }, audio, player, later, {})
        val jobs = NativeNarrationBoards(3, { true }, { chapter, _ -> processed.add(chapter) }, later)
        queue.boards = jobs
        queue.open(0, autoplay = false)
        assertNull(jobs.snapshot()["boardToken"])
        queue.resume()
        assertTrue(audio.requests.isEmpty())
        assertFalse(jobs.finish(1, 1, "ready"))
        assertTrue(jobs.finish(0, 1, "ready"))
        assertEquals("actor-0", audio.requests.single().key)
        audio.complete(0); player.ready()
        assertEquals(1, jobs.snapshot()["boardChapter"])
        assertEquals(1, audio.requests.size)
        player.ended()
        assertTrue(queue.state().loading)
        assertEquals(2, jobs.snapshot()["boardToken"])
        assertTrue(jobs.finish(1, 2, "ready"))
        assertEquals("actor-1", audio.requests.last().key)
        audio.complete(1); player.ready()
        assertEquals(2, jobs.snapshot()["boardChapter"])
        queue.pause()
        assertFalse(jobs.finish(2, 3, "ready"))
        assertEquals(setOf(0, 1), processed)
        assertFalse(jobs.complete)
        queue.open(2)
        assertEquals(4, jobs.snapshot()["boardToken"])
        assertTrue(jobs.finish(2, 4, "ready"))
        assertEquals("actor-2", audio.requests.last().key)
        assertTrue(jobs.complete)
        queue.close()
    }

    @Test fun boardTimeoutAndLongWindowDeclineKeepFallbackAndIgnoreLateAnswers() {
        val callbacks = mutableListOf<() -> Unit>()
        val jobs = NativeNarrationBoards(2, { true }, { _, _ -> error("late commit") }) { _, callback ->
            callbacks.add(callback)
            NativeNarrationQueue.Cancel {}
        }
        var resumed = 0
        jobs.request(0) { assertFalse(it); resumed++ }
        jobs.renew(0, 1)
        jobs.renew(0, 0)
        assertEquals(2, callbacks.size)
        callbacks.first().invoke()
        assertEquals(0, resumed)
        callbacks.last().invoke()
        assertEquals(1, resumed)
        assertFalse(jobs.pending(0))
        assertFalse(jobs.finish(0, 1, "ready"))
        assertTrue(jobs.request(1) { assertFalse(it); resumed++ })
        assertTrue(jobs.finish(1, 2, "windows"))
        assertTrue(jobs.warning!!.contains("长章"))
        callbacks.forEach { it() }
        assertEquals(2, resumed)
        jobs.close()
    }

    @Test fun aBodyItemStartsImmediatelyWithoutWaitingForAnotherParagraph() {
        val f = Fixture()
        f.queue.configurePreparation(2)
        f.queue.open(0); f.audio.complete(0)
        assertEquals(1, f.player.starts)
        assertEquals(1, f.audio.requests.size)
        f.queue.close()
    }

    @Test fun everySpokenTitleFragmentWaitsForTheFirstBodyItem() {
        val audio = Audio(); val player = Player()
        val queue = NativeNarrationQueue(1, {
            NativeNarrationQueue.Chapter("c", "甲乙", "甲乙丙", (0..2).map {
                NativeNarrationQueue.Clip("$it", it, it + 1, "{}")
            }, titleEnd = 2)
        }, audio, player, { _, _ -> NativeNarrationQueue.Cancel {} }, {})
        queue.configurePreparation(1)
        queue.open(0); audio.complete(0)
        assertEquals(3, audio.requests.size)
        audio.complete(2)
        assertEquals(0, player.starts)
        audio.complete(1)
        assertEquals(1, player.starts)
        queue.close()
    }
    @Test fun startupWaitsForTheNextClipAndBoundsParallelPrefetch() {
        val audio = Audio()
        val player = Player()
        val queue = NativeNarrationQueue(1, {
            NativeNarrationQueue.Chapter("c", "", "甲乙丙丁戊", (0..4).map {
                NativeNarrationQueue.Clip("$it", it, it + 1, "{}")
            }, titleEnd = 1)
        }, audio, player, { _, _ -> NativeNarrationQueue.Cancel {} }, {})
        queue.configurePreparation(2)
        queue.open(0)
        audio.complete(0)
        assertEquals(0, player.starts)
        assertEquals(listOf("0", "1", "2"), audio.requests.map { it.key })
        audio.complete(2)
        assertEquals(0, player.starts)
        audio.complete(1)
        assertEquals(1, player.starts)
        player.ready()
        assertEquals(3, audio.requests.size)
        queue.configurePreparation(3)
        assertEquals("3", audio.requests.last().key)
        queue.pause()
        assertTrue(audio.requests.last().cancelled)
        audio.complete(3)
        assertEquals(1, player.starts)
        queue.close()
    }

    @Test fun clearingPrefetchDuringStartupDoesNotStrandTheCurrentClip() {
        val audio = Audio()
        val player = Player()
        val queue = NativeNarrationQueue(1, {
            NativeNarrationQueue.Chapter("c", "", "甲乙", listOf(
                NativeNarrationQueue.Clip("a", 0, 1, "{}"),
                NativeNarrationQueue.Clip("b", 1, 2, "{}")), titleEnd = 1)
        }, audio, player, { _, _ -> NativeNarrationQueue.Cancel {} }, {})
        queue.configurePreparation(1)
        queue.open(0); audio.complete(0)
        assertEquals(0, player.starts)
        queue.cancelPrefetch()
        assertTrue(audio.requests[1].cancelled)
        assertEquals(1, player.starts)
        player.ready()
        assertEquals(2, audio.requests.size)
        queue.close()
    }
    @Test fun paragraphBoundaryMovesAcrossChaptersAndBackToThePreviousLastParagraph() {
        val audio = Audio()
        val player = Player()
        val queue = NativeNarrationQueue(2, { index ->
            NativeNarrationQueue.Chapter("$index", "", "甲。\n乙。丙。", listOf(
                NativeNarrationQueue.Clip("$index-a", 0, 2, "{}"),
                NativeNarrationQueue.Clip("$index-b", 3, 5, "{}"),
                NativeNarrationQueue.Clip("$index-c", 5, 7, "{}")))
        }, audio, player, { _, _ -> NativeNarrationQueue.Cancel {} }, {})
        queue.open(0, 2, autoplay = false)
        queue.skipParagraph(true)
        assertEquals(1, queue.state().chapter)
        assertEquals(0, queue.state().clip)
        queue.skipParagraph(false)
        assertEquals(0, queue.state().chapter)
        assertEquals(1, queue.state().clip)
        assertFalse(queue.state().wantPlay)
        queue.close()
    }
    @Test fun paragraphButtonsKeepChapterAndPausedStateAndSkipSentenceFragments() {
        val audio = Audio()
        val player = Player()
        val text = "甲。乙。\n丙。\n丁。"
        val clips = listOf(0 to 2, 2 to 4, 5 to 7, 8 to 10).mapIndexed { index, range ->
            NativeNarrationQueue.Clip("$index", range.first, range.second, "{}")
        }
        val queue = NativeNarrationQueue(1,
            { NativeNarrationQueue.Chapter("c", "", text, clips) }, audio, player,
            { _, _ -> NativeNarrationQueue.Cancel {} }, {})
        queue.open(0, 1, autoplay = false)
        queue.skipParagraph(true)
        assertEquals(2, queue.state().clip)
        assertFalse(queue.state().wantPlay)
        assertTrue(audio.requests.isEmpty())
        queue.skipParagraph(false)
        assertEquals(0, queue.state().clip)
        queue.open(0, 3, autoplay = false)
        queue.skipParagraph(true)
        assertEquals(3, queue.state().clip)
        queue.skipParagraph(false)
        assertEquals(2, queue.state().clip)
        queue.close()
    }

    @Test fun paragraphSkipPreservesAutoplayAndFencesOldSynthesis() {
        val audio = Audio()
        val player = Player()
        val queue = NativeNarrationQueue(1, {
            NativeNarrationQueue.Chapter("c", "", "甲。\n乙。", listOf(
                NativeNarrationQueue.Clip("first", 0, 2, "{}"),
                NativeNarrationQueue.Clip("next", 3, 5, "{}")))
        }, audio, player, { _, _ -> NativeNarrationQueue.Cancel {} }, {})
        queue.open(0)
        queue.skipParagraph(true)
        assertTrue(audio.requests.first().cancelled)
        assertEquals("next", audio.requests.last().key)
        audio.complete(0)
        assertEquals(0, player.starts)
        audio.complete(1); player.ready()
        assertTrue(queue.state().wantPlay)
        assertEquals(1, queue.state().clip)
        queue.close()
    }
    private class Audio : NativeNarrationQueue.Audio {
        data class Request(val key: String, val done: (File?, String?) -> Unit, var cancelled: Boolean = false)
        val requests = mutableListOf<Request>()
        val file = File.createTempFile("native-queue-", ".wav").apply { deleteOnExit(); writeBytes(ByteArray(64)) }
        var closed = 0
        var cacheAvailable = true
        var speechStarts: IntArray? = null
        var speechWindow: NativeNarrationSpeechWindow? = null
        override fun timing(clip: NativeNarrationQueue.Clip, text: String, durationMs: Long) =
            NativeNarrationSpeechTiming.create(text, speechStarts, durationMs, speechWindow)
        override fun cached(clip: NativeNarrationQueue.Clip) = cacheAvailable
        var retained = emptySet<String>()
        val invalidated = mutableListOf<String>()
        override fun invalidate(key: String) { invalidated.add(key) }
        override fun obtain(clip: NativeNarrationQueue.Clip, done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
            val request = Request(clip.key, done); requests.add(request)
            return NativeNarrationQueue.Cancel { request.cancelled = true }
        }
        fun complete(index: Int) { requests[index].done(file, null) }
        override fun retain(keys: Set<String>) { retained = keys }
        override fun close() { closed++ }
    }
    private class Player : NativeNarrationQueue.Player {
        override var positionMs = 0L
        override var durationMs = 9_000L
        var starts = 0
        var closed = 0
        var ready: () -> Unit = {}
        var ended: () -> Unit = {}
        var failed: (String) -> Unit = {}
        override fun play(file: File, positionMs: Long, ready: () -> Unit, ended: () -> Unit, failed: (String) -> Unit) {
            starts++; this.positionMs = positionMs; this.ready = ready; this.ended = ended; this.failed = failed
        }
        override fun stop() {}
        override fun close() { closed++ }
    }
    private class Fixture {
        val audio = Audio()
        val player = Player()
        var observer: ((NativeNarrationQueue.State) -> Unit)? = {}
        val loads = mutableListOf<Int>()
        val deadlines = mutableListOf<() -> Unit>()
        val queue = NativeNarrationQueue(3, { index ->
            loads.add(index)
            NativeNarrationQueue.Chapter("$index", "chapter $index", "hello", listOf(
                NativeNarrationQueue.Clip("clip-$index", 0, 5, "{system:hello}")))
        }, audio, player, { _, task ->
            deadlines.add(task); NativeNarrationQueue.Cancel { deadlines.remove(task) }
        }, { observer?.invoke(it) })
    }
    @Test fun seekingKeepsTheSessionLeaseAndNeverResumesAPausedDecoder() {
        val f = Fixture()
        f.queue.open(0); f.audio.complete(0); f.player.ready()
        val published = mutableListOf<NativeNarrationQueue.State>()
        f.observer = { published.add(it) }
        f.queue.seek(1500)
        assertTrue(published.any { it.loading })
        f.player.ready()
        assertTrue(published.all { it.wantPlay })
        assertTrue(f.queue.state().playing)
        assertEquals(1500L, f.queue.state().positionMs)
        f.queue.pause()
        val starts = f.player.starts
        published.clear()
        f.queue.seek(500)
        assertFalse(published.single().wantPlay)
        assertEquals(500L, published.single().positionMs)
        assertEquals(starts, f.player.starts)
        f.queue.close()
    }
    @Test fun trustedSpeechMarksDriveOffsetsAndTextSeekWithoutSpeedRescaling() {
        val f = Fixture()
        f.audio.speechStarts = intArrayOf(100, 500, 900, 2000, 3000)
        f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.player.positionMs = 1500
        assertEquals(2, f.queue.currentTextOffset())
        assertTrue(f.queue.seekText(3))
        assertEquals(2000L, f.player.positionMs)
        f.player.ready()
        f.queue.pause()
        assertEquals(3, f.queue.currentTextOffset())
        f.queue.resume(); f.player.ready()
        assertEquals(2000L, f.player.positionMs)
        f.queue.close()
    }
    @Test fun invalidOrUnavailableTimingKeepsTheClipStartFallback() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.player.positionMs = 1500
        assertEquals(0, f.queue.currentTextOffset())
        assertFalse(f.queue.seekText(3))
        f.audio.speechStarts = intArrayOf(0, 100, 200, 300, 9000)
        assertEquals(0, f.queue.currentTextOffset())
        assertFalse(f.queue.seekText(3))
        f.queue.close()
    }
    @Test fun decodedPcmWindowDrivesProgressWhenProviderMarksAreUnavailable() {
        val f = Fixture()
        f.audio.speechWindow = NativeNarrationSpeechWindow(1000, 100, 900, emptyList())
        f.player.durationMs = 2000
        f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.player.positionMs = 1000
        assertEquals(2, f.queue.currentTextOffset())
        assertTrue(f.queue.seekText(3))
        assertEquals(1160L, f.player.positionMs)
        f.queue.close()
    }
    @Test fun continuesIntoUnsynthesizedChapterWithoutUiOrEngine() {
        val f = Fixture()
        f.queue.open(0)
        f.audio.complete(0); f.player.ready()
        f.observer = null // The UI bridge has gone away. No callbacks into Dart exist.
        f.player.ended() // Cancel pending prefetch, then synthesize the next chapter natively.
        assertTrue(f.audio.requests[1].cancelled)
        assertEquals("clip-1", f.audio.requests[2].key)
        f.audio.complete(2); f.player.ready()
        assertEquals(1, f.queue.state().chapter)
        assertTrue(f.queue.state().playing)
        f.queue.close()
    }
    @Test fun latePrefetchAfterPauseCannotRestartOrReplaceCurrentClip() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.player.positionMs = 2345
        f.queue.pause()
        assertTrue(f.audio.requests[1].cancelled)
        f.audio.complete(1)
        assertEquals(1, f.player.starts)
        f.queue.resume()
        assertEquals(2345L, f.player.positionMs)
        assertEquals(2, f.player.starts)
        assertEquals(2, f.audio.requests.size) // Resume reuses current completed file.
        f.queue.close()
    }
    @Test fun pauseDuringSynthesisFencesLateResult() {
        val f = Fixture(); f.queue.open(0); f.queue.pause(); f.audio.complete(0)
        assertEquals(0, f.player.starts)
        assertTrue(f.audio.requests[0].cancelled)
        assertFalse(f.queue.state().loading)
        f.queue.close()
    }
    @Test fun decoderCallbacksFromOldChapterCannotAdvanceReplacement() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0)
        val ready = f.player.ready; val ended = f.player.ended
        f.queue.open(2); ready(); ended()
        assertEquals(2, f.queue.state().chapter)
        assertFalse(f.queue.state().playing)
        f.queue.close()
    }
    @Test fun readyPrefetchIsReusedAcrossChapterBoundary() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.audio.complete(1); f.player.ended()
        assertEquals(2, f.player.starts)
        assertEquals(2, f.audio.requests.size)
        assertEquals(1, f.queue.state().chapter)
        f.queue.close()
    }
    @Test fun decoderTimeoutPausesAndFencesLateReady() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0)
        f.deadlines.single().invoke(); f.player.ready()
        assertFalse(f.queue.state().wantPlay)
        assertFalse(f.queue.state().loading)
        assertNotNull(f.queue.state().error)
        f.queue.close()
    }
    @Test fun closeCancelsAllJobsAndDisposesExactlyOnce() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0); f.player.ready()
        f.queue.close(); f.queue.close(); f.audio.complete(1); f.player.ended()
        assertEquals(1, f.audio.closed); assertEquals(1, f.player.closed)
        assertTrue(f.audio.requests[1].cancelled)
        assertEquals(1, f.player.starts)
        assertTrue(f.deadlines.isEmpty())
    }
    @Test fun decoderFailureDiscardsBadCacheBeforeExplicitRetry() {
        val f = Fixture(); f.queue.open(0); f.audio.complete(0)
        f.player.failed("decode failed")
        assertEquals(listOf("clip-0"), f.audio.invalidated)
        assertFalse(f.queue.state().wantPlay)
        f.queue.resume()
        assertEquals(2, f.audio.requests.size)
        assertEquals("clip-0", f.audio.requests.last().key)
        f.queue.close()
    }
    @Test fun pauseFromStateObserverPreventsStartingNextSynthesis() {
        val f = Fixture()
        f.observer = { state -> if (state.loading) f.queue.pause() }
        f.queue.open(0)
        assertTrue(f.audio.requests.isEmpty())
        assertFalse(f.queue.state().wantPlay)
        f.queue.close()
    }
    @Test fun coldResumeWithoutTheSavedFileDoesNotSeekIntoRegeneratedAudio() {
        val f = Fixture(); f.audio.cacheAvailable = false
        f.queue.open(0, positionMs = 2345, autoplay = false)
        f.queue.resume(); f.audio.complete(0)
        assertEquals(0L, f.player.positionMs)
        f.queue.close()
    }
    @Test fun pausedOpenDoesNotSynthesizeOrPlay() {
        val f = Fixture(); f.queue.open(1, positionMs = 1250, autoplay = false)
        assertTrue(f.audio.requests.isEmpty())
        f.queue.resume(); f.audio.complete(0)
        assertEquals(1250L, f.player.positionMs)
        f.queue.close()
    }
}
