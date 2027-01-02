package com.fqapp.fqapp

import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationPcmStreamTest {
    private fun withStream(limit: Long = 20L * 1024 * 1024, block: (NativeNarrationPcmStream, () -> Int) -> Unit) {
        val directory = Files.createTempDirectory("narration-stream-").toFile()
        var announcements = 0
        val stream = NativeNarrationPcmStream(File(directory, "speech.wav"), limit) { announcements++ }
        try { block(stream) { announcements } } finally { stream.close(); directory.deleteRecursively() }
    }

    @Test fun firstPcmIsReadableBeforeCompletionAndNextReadWaitsForProduction() = withStream { stream, announcements ->
        stream.begin(16_000, 2, 1)
        val first = ByteArray(6400) { (it % 127).toByte() }
        stream.offer(first)
        assertEquals(1, announcements())
        assertEquals(0L, stream.durationMs)
        val read = ByteArray(first.size)
        assertEquals(first.size, stream.readAt(44, read, 0, read.size))
        assertArrayEquals(first, read)
        val worker = Executors.newSingleThreadExecutor()
        val entered = CountDownLatch(1)
        try {
            val next = worker.submit<Int> {
                entered.countDown()
                stream.readAt(44L + first.size, read, 0, 4)
            }
            assertTrue(entered.await(1, TimeUnit.SECONDS))
            assertThrows(TimeoutException::class.java) { next.get(50, TimeUnit.MILLISECONDS) }
            stream.offer(byteArrayOf(1, 2, 3, 4))
            assertEquals(4, next.get(1, TimeUnit.SECONDS))
            assertArrayEquals(byteArrayOf(1, 2, 3, 4), read.copyOf(4))
            assertEquals(1, announcements())
            stream.finish()
            assertEquals(200L, stream.durationMs)
        } finally { worker.shutdownNow() }
    }

    @Test fun completionPatchesWavLengthsAndRepeatedEofNeverWaitsAgain() = withStream { stream, _ ->
        stream.begin(8000, 2, 2)
        stream.offer(ByteArray(3200))
        stream.finish()
        assertEquals(100L, stream.durationMs)
        val header = ByteArray(44)
        assertEquals(44, stream.readAt(0, header, 0, header.size))
        val values = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN)
        assertEquals(3236, values.getInt(4))
        assertEquals(3200, values.getInt(40))
        repeat(2) { assertEquals(-1, stream.readAt(3244, ByteArray(1), 0, 1)) }
    }

    @Test fun closingOneReaderUnblocksItAndOtherReadersCanResumeAtTheSameOffset() = withStream { stream, _ ->
        stream.begin(16_000, 2, 1)
        stream.offer(byteArrayOf(1, 2))
        val worker = Executors.newSingleThreadExecutor()
        val cancelled = AtomicBoolean(false)
        val entered = CountDownLatch(1)
        try {
            val waiting = worker.submit<Boolean> {
                entered.countDown()
                try { stream.readAt(46, ByteArray(2), 0, 2) { cancelled.get() }; false }
                catch (_: IOException) { true }
            }
            assertTrue(entered.await(1, TimeUnit.SECONDS))
            cancelled.set(true); stream.wakeReaders()
            assertTrue(waiting.get(1, TimeUnit.SECONDS))
            stream.offer(byteArrayOf(3, 4))
            val resumed = ByteArray(2)
            assertEquals(2, stream.readAt(46, resumed, 0, 2))
            assertArrayEquals(byteArrayOf(3, 4), resumed)
        } finally { worker.shutdownNow() }
    }

    @Test fun productionFailureUnblocksReadersAndDoesNotEndAsSuccess() = withStream { stream, _ ->
        stream.begin(16_000, 2, 1)
        stream.offer(byteArrayOf(1, 2))
        stream.fail("连接已中断")
        assertTrue(stream.failed)
        assertThrows(IOException::class.java) { stream.readAt(0, ByteArray(44), 0, 44) }
        stream.finish()
        assertEquals(0L, stream.durationMs)
    }

    @Test fun unsupportedEncodingLeavesTheCompleteFileFallbackInCharge() = withStream { stream, announcements ->
        stream.begin(16_000, 4, 1)
        stream.offer(ByteArray(64))
        assertEquals(0, announcements())
        assertFalse(stream.hasAudio)
        assertTrue(stream.failed)
        assertEquals(0L, stream.byteCount)
    }

    @Test fun limitAndTruncatedFramesFailClosed() {
        withStream(80) { stream, announcements ->
            stream.begin(16_000, 2, 1)
            stream.offer(ByteArray(32))
            assertEquals(1, announcements())
            stream.offer(ByteArray(8))
            assertTrue(stream.failed)
            assertEquals(76L, stream.byteCount)
        }
        withStream { stream, _ ->
            stream.begin(16_000, 2, 1)
            stream.offer(ByteArray(3))
            stream.finish()
            assertTrue(stream.failed)
            assertThrows(IOException::class.java) { stream.readAt(44, ByteArray(3), 0, 3) }
        }
    }

    @Test fun vendorBuffersAreCopiedToDiskAndSeekReadersDoNotConsumeEachOther() = withStream { stream, _ ->
        stream.begin(16_000, 2, 1)
        val vendor = byteArrayOf(1, 2, 3, 4)
        stream.offer(vendor)
        vendor.fill(0)
        repeat(2) {
            val received = ByteArray(4)
            assertEquals(4, stream.readAt(44, received, 0, 4))
            assertArrayEquals(byteArrayOf(1, 2, 3, 4), received)
        }
    }
}
