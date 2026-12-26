package com.fqapp.fqapp

import android.os.CancellationSignal
import android.os.Handler
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.stubbing.Answer
import java.io.InputStream
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class BookSourceReadsTest {
    private val completions = LinkedBlockingQueue<Runnable>()
    private val timers = mutableListOf<Runnable>()
    private val delays = mutableListOf<Long>()
    private val main = mock(Handler::class.java, Answer { call ->
        when (call.method.name) {
            "post" -> completions.add(call.getArgument(0))
            "postDelayed" -> {
                delays.add(call.getArgument(1))
                timers.add(call.getArgument(0))
            }
            "removeCallbacks" -> {
                timers.remove(call.getArgument<Runnable>(0))
                null
            }
            else -> null
        }
    })
    private val cancelled = CountDownLatch(1)
    private val reads = BookSourceReads(main) {
        mock(CancellationSignal::class.java, Answer { call ->
            if (call.method.name == "cancel") cancelled.countDown()
            null
        })
    }
    private val payload = mapOf("name" to "updated.txt", "bytes" to "B".toByteArray())
    private fun hash(text: String) = MessageDigest.getInstance("SHA-256").digest(text.toByteArray())

    @After
    fun close() = reads.close()

    private fun complete() {
        checkNotNull(completions.poll(5, TimeUnit.SECONDS)) { "Missing provider reply" }.run()
    }

    @Test
    fun slowReadDoesNotBlockOtherBooksAndReopenConsumesItsResultOnce() {
        val unblock = CountDownLatch(1)
        val attempts = AtomicInteger()
        val slow: (BookSourceReads.Read) -> Map<String, Any?>? = { read ->
            read.verifiedPayload(hash("B")) {
                attempts.incrementAndGet()
                unblock.await()
                payload
            }
        }
        val replies = mutableListOf<Map<String, Any?>?>()
        reads.read("cloud", "v1", slow) { replies.add(it.getOrThrow()) }
        assertEquals(4500L, delays.last())
        timers.single().run()
        reads.read("cloud", "v1", slow) { replies.add(it.getOrThrow()) }
        assertEquals(listOf(null, null), replies)

        reads.read("local", "v1", { payload }) { replies.add(it.getOrThrow()) }
        complete()
        assertEquals(payload, replies.last())
        unblock.countDown()
        complete()
        assertEquals(3, replies.size)
        reads.read("cloud", "v1", slow) { replies.add(it.getOrThrow()) }
        assertEquals(15_000L, delays.last())
        complete()
        assertEquals(listOf(null, null, payload, payload), replies)
        assertEquals(1, attempts.get())
        reads.read("cloud", "v1", { null }) { replies.add(it.getOrThrow()) }
        complete()
        assertEquals(5, replies.size)
        assertNull(replies.last())
    }

    @Test
    fun lateResultIsDiscardedForDifferentHashOrReleasedToken() {
        for (release in listOf(false, true)) {
            var replies = 0
            val started = CountDownLatch(1)
            reads.read("book", "old", {
                started.countDown()
                payload
            }) {
                assertNull(it.getOrThrow())
                replies++
            }
            assertTrue(started.await(5, TimeUnit.SECONDS))
            timers.single().run()
            if (release) reads.forget("book")
            complete()
            reads.read("book", if (release) "old" else "new", { null }) {
                assertNull(it.getOrThrow())
                replies++
            }
            complete()
            assertEquals(2, replies)
            assertTrue(timers.isEmpty())
        }
    }

    @Test
    fun reopeningRechecksLateSnapshotAfterRevertFurtherEditOrLossOfAccess() {
        val previousHash = hash("A").joinToString("") { "%02x".format(it) }
        for (current in listOf("A", "C", null)) {
            val replies = mutableListOf<Result<Map<String, Any?>?>>()
            reads.read("book", previousHash, { payload }) { replies.add(it) }
            timers.single().run()
            complete()
            val updated = mapOf("bytes" to "C".toByteArray())
            reads.read("book", previousHash, { read ->
                if (current == null) throw SecurityException()
                read.verifiedPayload(hash(current)) { updated }
            }) { replies.add(it) }
            complete()
            assertEquals(2, replies.size)
            assertNull(replies.first().getOrThrow())
            when (current) {
                null -> assertTrue(replies.last().exceptionOrNull() is SecurityException)
                "A" -> assertNull(replies.last().getOrThrow())
                else -> assertEquals(updated, replies.last().getOrThrow())
            }
        }
    }

    @Test
    fun twoStalledCloudReadsCannotStarveLocalDocuments() {
        val started = CountDownLatch(2)
        val blocked = CountDownLatch(1)
        val replies = mutableListOf<Map<String, Any?>?>()
        for (i in 1..2) {
            reads.read("cloud$i", "old", { read ->
                read.fromProvider("cloud") {
                    started.countDown()
                    blocked.await()
                    payload
                }
            }) { replies.add(it.getOrThrow()) }
        }
        assertTrue(started.await(5, TimeUnit.SECONDS))
        timers.toList().forEach { it.run() }
        for (provider in listOf("cloud", "second.cloud")) {
            reads.read(provider, "old", { read ->
                read.fromProvider(provider) { error("Provider should not occupy the last worker") }
            }) { replies.add(it.getOrThrow()) }
            complete()
        }
        reads.read("local", "old", { read ->
            read.fromProvider("com.android.externalstorage.documents") { payload }
        }) { replies.add(it.getOrThrow()) }
        complete()
        assertEquals(listOf(null, null, null, null, payload), replies)
        blocked.countDown()
        complete()
        complete()
        assertTrue(timers.isEmpty())
    }

    @Test
    fun hardDeadlineCancelsProviderClosesBlockedPipeAndIgnoresLateReply() {
        val started = CountDownLatch(1)
        val closed = CountDownLatch(1)
        val pipe = object : InputStream() {
            override fun read(): Int {
                started.countDown()
                while (true) {
                    try {
                        closed.await()
                        return -1
                    } catch (_: InterruptedException) {
                        // Some providers ignore a Java interrupt while a pipe is open.
                    }
                }
            }
            override fun close() = closed.countDown()
        }
        val replies = mutableListOf<Map<String, Any?>?>()
        reads.read("book", "old", { read ->
            read.reading(pipe) { it.read() }
            payload
        }) { replies.add(it.getOrThrow()) }
        assertTrue(started.await(5, TimeUnit.SECONDS))
        timers.single().run()
        assertEquals(listOf(null), replies)
        assertEquals(25_500L, delays.last())
        timers.single().run()
        assertTrue(cancelled.await(5, TimeUnit.SECONDS))
        assertTrue(closed.await(5, TimeUnit.SECONDS))
        complete()
        assertTrue(timers.isEmpty())
        reads.read("book", "old", { null }) { replies.add(it.getOrThrow()) }
        assertEquals(4500L, delays.last())
        complete()
        assertEquals(listOf(null, null), replies)
    }
}
