package com.fqapp.fqapp

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationEncodedStreamTest {
    private fun fixture(name: String): ByteArray {
        val path = "src/androidTest/assets/read_aloud_encoded/$name"
        return listOf(File(path), File("app/$path"), File("android/app/$path"))
            .first { it.isFile }.readBytes()
    }

    @Test fun realCodecsAreDetectedAcrossSingleByteAndNetworkSizedFragments() {
        for ((file, mime) in listOf("tone.mp3" to "audio/mpeg", "tone.aac" to "audio/aac", "tone.opus" to "audio/ogg")) {
            val data = fixture(file)
            for (chunk in listOf(1, 97, 8192)) {
                val probe = NativeNarrationEncodedProbe()
                var at = 0
                while (at < data.size) {
                    val end = minOf(at + chunk, data.size)
                    probe.offer(data.copyOfRange(at, end)); at = end
                }
                assertTrue("$file / $chunk must identify complete frames", probe.ready)
                assertEquals(mime, probe.mimeType)
                probe.finish()
                assertTrue("$file must report measured duration", probe.durationMs in 6000L..6100L)
            }
        }
    }

    @Test fun unsupportedAndTruncatedInputsRemainEligibleForTheCompleteFileFallback() {
        for (header in listOf("{\"audio\":123}", "RIFF0000WAVE", "0000ftypisom", "fLaC0000")) {
            val probe = NativeNarrationEncodedProbe()
            assertThrows(Exception::class.java) { probe.offer(header.toByteArray()) }
            assertFalse(probe.ready)
        }
        for (name in listOf("tone.mp3", "tone.aac", "tone.opus")) {
            val data = fixture(name)
            val probe = NativeNarrationEncodedProbe()
            probe.offer(data.copyOf(data.size - 1))
            assertThrows(IllegalArgumentException::class.java) { probe.finish() }
        }
        val damaged = fixture("tone.opus").also { it[100] = (it[100].toInt() xor 1).toByte() }
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationEncodedProbe().offer(damaged) }
    }

    @Test fun spoolPublishesOnceKeepsDurationUnknownAndCanReopenAtAnyByte() {
        val root = Files.createTempDirectory("encoded-spool-").toFile()
        var announced = 0
        val stream = NativeNarrationEncodedStream(File(root, "audio.part"), firstAudio = { announced++ })
        try {
            val data = fixture("tone.mp3")
            stream.offer(data.copyOfRange(0, data.size / 2))
            assertEquals(1, announced); assertTrue(stream.hasAudio)
            assertEquals(0L, stream.durationMs)
            val actual = ByteArray(10)
            assertEquals(10, stream.readAt(100, actual, 0, 10))
            assertArrayEquals(data.copyOfRange(100, 110), actual)
            stream.offer(data.copyOfRange(data.size / 2, data.size)); stream.finish()
            assertEquals(1, announced); assertFalse(stream.failed)
            assertTrue(stream.durationMs in 6000L..6100L)
            assertEquals(-1, stream.readAt(data.size.toLong(), actual, 0, actual.size))
        } finally { stream.close(); assertFalse(stream.file.exists()); root.deleteRecursively() }
    }

    @Test fun unpublishedRetryResetsItsPartialHeaderWithoutChangingPublishedAudio() {
        val root = Files.createTempDirectory("encoded-retry-").toFile()
        val stream = NativeNarrationEncodedStream(File(root, "audio.part"))
        try {
            stream.offer(byteArrayOf(0xff.toByte()))
            stream.resetUnpublished()
            val data = fixture("tone.aac")
            stream.offer(data)
            assertTrue(stream.hasAudio)
            stream.resetUnpublished()
            assertEquals(data.size.toLong(), stream.byteCount)
            stream.finish(); assertFalse(stream.failed)
        } finally { stream.close(); root.deleteRecursively() }
    }

    @Test fun sizeLimitAndReleaseWakeReadersWithoutUnboundedBuffers() {
        val root = Files.createTempDirectory("encoded-cancel-").toFile()
        val stream = NativeNarrationEncodedStream(File(root, "audio.part"))
        val waiting = CountDownLatch(1); val exited = CountDownLatch(1)
        val failed = AtomicBoolean()
        val reader = Thread {
            waiting.countDown()
            try { stream.readAt(0, ByteArray(1), 0, 1) }
            catch (_: IOException) { failed.set(true) }
            finally { exited.countDown() }
        }
        try {
            reader.start(); assertTrue(waiting.await(2, TimeUnit.SECONDS))
            stream.close(); assertTrue(exited.await(2, TimeUnit.SECONDS)); assertTrue(failed.get())
            val limited = NativeNarrationEncodedStream(File(root, "limited.part"), 64)
            try {
                limited.offer(fixture("tone.mp3")); assertTrue(limited.failed)
                assertFalse(limited.hasAudio); assertEquals(0L, limited.byteCount)
            } finally { limited.close() }
        } finally { stream.close(); reader.join(2000); root.deleteRecursively() }
    }
}
