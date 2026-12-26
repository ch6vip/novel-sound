package com.fqapp.fqapp

import android.os.Handler
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito.mock
import org.mockito.stubbing.Answer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class BookSourceReadsTest {
    private val completions = LinkedBlockingQueue<Runnable>()
    private val timers = mutableListOf<Runnable>()
    private val main = mock(Handler::class.java, Answer { call ->
        when (call.method.name) {
            "post" -> completions.add(call.getArgument(0))
            "postDelayed" -> timers.add(call.getArgument(0))
            "removeCallbacks" -> {
                timers.remove(call.getArgument<Runnable>(0))
                null
            }
            else -> null
        }
    })
    private val reads = BookSourceReads(main)
    private val payload = mapOf("name" to "updated.txt")

    @After
    fun close() = reads.close()

    private fun complete() {
        checkNotNull(completions.poll(5, TimeUnit.SECONDS)) { "Missing provider reply" }.run()
    }

    @Test
    fun slowReadDoesNotBlockOtherBooksAndReopenConsumesItsResultOnce() {
        val unblock = CountDownLatch(1)
        val attempts = AtomicInteger()
        val slow = {
            attempts.incrementAndGet()
            unblock.await()
            payload
        }
        val replies = mutableListOf<Map<String, Any?>?>()
        reads.read("cloud", "v1", slow) { replies.add(it.getOrThrow()) }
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
            reads.read("book", "old", { payload }) {
                assertNull(it.getOrThrow())
                replies++
            }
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
}
