package com.fqapp.fqapp

import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class TtsFileSynthesizerTest {
    private val directory = Files.createTempDirectory("tts-files").toFile()
    private val tasks = ArrayDeque<() -> Unit>()
    private val engines = mutableListOf<FakeEngine>()
    private var timeout: (() -> Unit)? = null
    private val replies = mutableListOf<Pair<File?, TtsFileSynthesizer.Failure?>>()
    private val worker = TtsFileSynthesizer(
        directory,
        { _, initialized -> FakeEngine(initialized).also { engines.add(it) } },
        { tasks.add(it) },
        { task -> timeout = task; { if (timeout === task) timeout = null } },
    )
    private fun drain() { while (tasks.isNotEmpty()) tasks.removeFirst()() }
    private fun spec(id: String = "a", engine: String = "engine.a") =
        TtsFileSynthesizer.Spec(id, "测试", engine, "voice", 1.5f, 1.2f)
    private fun start(id: String = "a", engine: String = "engine.a") {
        worker.synthesize(spec(id, engine)) { file, error -> replies.add(file to error) }
    }
    private fun ready() { engines.last().initialized(true); drain() }
    @After fun cleanup() { worker.close(); directory.deleteRecursively() }

    @Test fun successfulOutputReusesEngineAndDuplicateCallbackCannotDeletePublishedFile() {
        start(); ready()
        val engine = engines.single()
        engine.finish(100); drain()
        assertNull(replies.single().second)
        val file = replies.single().first!!
        assertEquals(100L, file.length())
        engine.finish(100); drain()
        assertTrue(file.exists())
        assertEquals(1, replies.size)
        start("b")
        assertEquals(1, engines.size)
        assertEquals(2, engine.started)
        assertEquals(1.5f, engine.spec!!.rate)
        assertEquals(1.2f, engine.spec!!.pitch)
    }

    @Test fun cancelDuringInitializationSuppressesLateInitAndDoesNotCancelSuccessor() {
        start()
        val old = engines.single()
        worker.cancel("a")
        assertTrue(old.closed)
        start("b")
        worker.cancel("a")
        old.initialized(true); drain()
        assertEquals(0, old.started)
        ready()
        engines.last().finish(100); drain()
        assertEquals(2, replies.size)
        assertEquals("cancelled", replies.first().second?.kind)
        assertNull(replies.last().second)
    }

    @Test fun cancellationDeletesLateOutputAndIgnoresOldCompletion() {
        start(); ready()
        val old = engines.single()
        worker.cancel("a")
        start("b"); ready()
        old.finish(100); drain()
        assertFalse(old.file!!.exists())
        assertEquals(1, replies.size)
        engines.last().finish(100); drain()
        assertNull(replies.last().second)
        assertTrue(replies.last().first!!.exists())
    }

    @Test fun timeoutShutsDownEngineAndNextRequestCanRetry() {
        start(); ready()
        timeout!!.invoke()
        assertTrue(engines.single().closed)
        assertNotNull(replies.single().second)
        start("b"); ready()
        engines.last().finish(100); drain()
        assertNull(replies.last().second)
    }

    @Test fun switchingEngineClosesOldEngineBeforeNewSynthesis() {
        start(); ready()
        engines.single().finish(100); drain()
        start("b", "engine.b")
        assertTrue(engines.first().closed)
        assertEquals(0, engines.last().started)
        ready()
        assertEquals(1, engines.last().started)
    }

    @Test fun rejectedEmptyAndFailedOutputNeverPublishesFile() {
        start(); ready()
        engines.last().finish(44); drain()
        assertEquals("empty", replies.last().second?.kind)
        assertTrue(directory.listFiles()!!.isEmpty())
        start("b")
        engines.last().accepted = false
        ready()
        assertEquals("rejected", replies.last().second?.kind)
        start("c"); ready()
        engines.last().finish(100, false); drain()
        assertEquals("synthesis", replies.last().second?.kind)
        assertEquals(-5, replies.last().second?.nativeCode)
        assertTrue(directory.listFiles()!!.isEmpty())
    }

    @Test fun closeCompletesPendingResultExactlyOnce() {
        start(); ready()
        val engine = engines.single()
        worker.close()
        engine.finish(100); drain()
        worker.close()
        assertEquals(1, replies.size)
        assertNotNull(replies.single().second)
        assertTrue(directory.listFiles()!!.isEmpty())
    }

    @Test fun busyRequestIsRejectedWithoutDisturbingActiveRequest() {
        start(); ready()
        start("b")
        assertEquals(1, engines.size)
        assertNotNull(replies.single().second)
        engines.single().finish(100); drain()
        assertNull(replies.last().second)
    }

    @Test fun sentenceBoundaryPunctuationMayExceedThePrefetchTarget() {
        for ((index, suffix) in listOf("。", "。”」").withIndex()) {
            worker.synthesize(spec("long-$index").copy(text = "甲".repeat(300) + suffix)) { file, error ->
                replies.add(file to error)
            }
            if (index == 0) ready()
            engines.last().finish(100); drain()
            assertNull(replies.last().second)
        }
    }

    @Test fun platformLimitStillRejectsOversizedInputWithoutStartingEngine() {
        worker.synthesize(spec().copy(text = "甲".repeat(4001))) { file, error -> replies.add(file to error) }
        assertNotNull(replies.single().second)
        assertTrue(engines.isEmpty())
    }

    @Test fun timeoutCanReplyBeforeVendorCleanupAndSkipQueuedCalls() {
        val vendor = ArrayDeque<() -> Unit>()
        val async = TtsFileSynthesizer(
            directory,
            { _, initialized ->
                TtsFileSynthesizer.AsyncEngine(
                    { vendor.add(it) }, { vendor.clear() }, initialized,
                ) { callback -> FakeEngine(callback).also { engines.add(it) } }
            },
            { tasks.add(it) },
            { task -> timeout = task; { timeout = null } },
        )
        async.synthesize(spec()) { file, failure -> replies.add(file to failure) }
        assertTrue(engines.isEmpty())
        vendor.removeFirst()()
        ready()
        assertEquals(0, engines.single().started)
        timeout!!.invoke()
        assertEquals("timeout", replies.single().second?.kind)
        assertFalse(engines.single().closed)
        vendor.removeFirst()()
        assertTrue(engines.single().closed)
        assertEquals(0, engines.single().started)
        assertTrue(vendor.isEmpty())
    }

    @Test fun asyncEnginePropagatesExplicitRejectionAndClosesOnlyOnce() {
        val fake = FakeEngine({}).apply { accepted = false }
        val async = TtsFileSynthesizer.AsyncEngine(
            { tasks.add(it) }, { tasks.clear() }, {},
        ) { fake }
        val file = File(directory, "sample.wav")
        async.synthesize(spec(), file) { replies.add(null to it) }
        assertTrue(replies.isEmpty())
        drain()
        assertEquals("rejected", replies.single().second?.kind)
        async.close()
        async.close()
        assertEquals(1, tasks.size)
        drain()
        assertTrue(fake.closed)
    }

    @Test fun cleanupRemovesOnlyTheFailedFileRecreatedDuringCancellation() {
        val fake = FakeEngine({})
        val async = TtsFileSynthesizer.AsyncEngine(
            { tasks.add(it) }, { tasks.clear() }, {},
        ) { fake }
        drain()
        val failed = File(directory, "failed.wav")
        val published = File(directory, "published.wav").apply { writeText("ok") }
        async.close(failed)
        failed.writeText("late write")
        drain()
        assertFalse(failed.exists())
        assertTrue(published.exists())
    }

    @Test fun audioCallbacksArriveBeforeTheFileResultAndLateCancelledAudioIsFenced() {
        val events = mutableListOf<String>()
        worker.synthesize(spec(), object : TtsFileSynthesizer.Audio {
            override fun begin(sampleRate: Int, encoding: Int, channels: Int) { events.add("$sampleRate/$encoding/$channels") }
            override fun available(bytes: ByteArray) { events.add(bytes.joinToString(",")) }
            override fun range(start: Int, end: Int, frame: Int) { events.add("$start-$end@$frame") }
        }) { file, error -> replies.add(file to error) }
        ready()
        val old = engines.single().audio!!
        old.begin(16_000, 2, 1)
        old.available(byteArrayOf(1, 2))
        old.range(0, 1, 1600)
        assertEquals(listOf("16000/2/1", "1,2", "0-1@1600"), events)
        assertTrue(replies.isEmpty())
        worker.cancel("a")
        old.begin(8000, 2, 1)
        old.available(byteArrayOf(3, 4))
        old.range(1, 2, 3200)
        assertEquals(3, events.size)
        assertEquals("cancelled", replies.single().second?.kind)
    }

    @Test fun anEngineWithoutAudioCallbacksStillReturnsTheFullFile() {
        var chunks = 0
        worker.synthesize(spec(), object : TtsFileSynthesizer.Audio {
            override fun begin(sampleRate: Int, encoding: Int, channels: Int) {}
            override fun available(bytes: ByteArray) { chunks++ }
        }) { file, error -> replies.add(file to error) }
        ready()
        engines.last().finish(100)
        drain()
        assertEquals(0, chunks)
        assertNull(replies.single().second)
        assertEquals(100L, replies.single().first!!.length())
    }

    private class FakeEngine(val initialized: (Boolean) -> Unit) : TtsFileSynthesizer.Engine {
        var started = 0
        var closed = false
        var accepted = true
        var file: File? = null
        var spec: TtsFileSynthesizer.Spec? = null
        var audio: TtsFileSynthesizer.Audio? = null
        var complete: ((TtsFileSynthesizer.Failure?) -> Unit)? = null
        override fun synthesize(spec: TtsFileSynthesizer.Spec, file: File, complete: (TtsFileSynthesizer.Failure?) -> Unit): TtsFileSynthesizer.Failure? {
            started++
            this.spec = spec
            this.file = file
            this.complete = complete
            return if (accepted) null else TtsFileSynthesizer.Failure("rejected", "拒绝")
        }
        override fun synthesizeStreaming(spec: TtsFileSynthesizer.Spec, file: File, audio: TtsFileSynthesizer.Audio?, complete: (TtsFileSynthesizer.Failure?) -> Unit): TtsFileSynthesizer.Failure? {
            this.audio = audio
            return synthesize(spec, file, complete)
        }
        fun finish(size: Int, success: Boolean = true) {
            file!!.writeBytes(ByteArray(size))
            complete!!(if (success) null else TtsFileSynthesizer.Failure("synthesis", "异常", -5))
        }
        override fun close(failedFile: File?) { closed = true }
    }
}
