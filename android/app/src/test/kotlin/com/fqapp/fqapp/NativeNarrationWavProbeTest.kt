package com.fqapp.fqapp

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationWavProbeTest {
    private fun chunk(tag: String, bytes: ByteArray): ByteArray = ByteBuffer.allocate(8 + bytes.size + (bytes.size and 1))
        .order(ByteOrder.LITTLE_ENDIAN).apply { put(tag.toByteArray()).putInt(bytes.size).put(bytes) }.array()

    private fun format(bits: Int = 16, channels: Int = 1, encoding: Int = 1, extensible: Boolean = false): ByteArray =
        ByteBuffer.allocate(if (extensible) 40 else 16).order(ByteOrder.LITTLE_ENDIAN).apply {
            val frame = channels * bits / 8
            putShort((if (extensible) 0xfffe else encoding).toShort()).putShort(channels.toShort())
            putInt(16_000).putInt(16_000 * frame).putShort(frame.toShort()).putShort(bits.toShort())
            if (extensible) {
                putShort(22).putShort(bits.toShort()).putInt(if (channels == 1) 4 else 3)
                putInt(encoding).putShort(0).putShort(0x10).put(byteArrayOf(0x80.toByte(), 0, 0, 0xaa.toByte(), 0, 0x38, 0x9b.toByte(), 0x71))
            }
        }.array()

    private fun riff(vararg chunks: ByteArray): ByteArray {
        val size = chunks.sumOf { it.size }
        return ByteBuffer.allocate(12 + size).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()).putInt(4 + size).put("WAVE".toByteArray())
            chunks.forEach { put(it) }
        }.array()
    }

    @Test fun pcmAndFloatWavAreDetectedAcrossArbitraryHeaderAndSampleSplits() {
        for ((bits, encoding, extensible) in listOf(
            Triple(8, 1, false), Triple(16, 1, false), Triple(24, 1, false), Triple(32, 1, false),
            Triple(32, 3, false), Triple(16, 1, true), Triple(32, 3, true),
        )) {
            val bytes = riff(chunk("JUNK", byteArrayOf(7, 8, 9)), chunk("fmt ", format(bits, 2, encoding, extensible)),
                chunk("data", ByteArray(16_000 * 2 * bits / 8)), chunk("LIST", byteArrayOf(3)))
            for (size in listOf(1, 7, 8192)) {
                val probe = NativeNarrationEncodedProbe()
                var at = 0
                while (at < bytes.size) {
                    val end = minOf(at + size, bytes.size)
                    probe.offer(bytes.copyOfRange(at, end)); at = end
                }
                assertTrue("$bits/$encoding/$extensible/$size", probe.ready)
                assertEquals("audio/wav", probe.mimeType)
                probe.finish()
                assertEquals(1000L, probe.durationMs)
            }
        }
    }

    @Test fun headersAndPartialFramesCannotPublishAudioAndLargeMetadataDoesNotBlockProgress() {
        val bytes = riff(chunk("JUNK", ByteArray(180_001)), chunk("fmt ", format()), chunk("data", ByteArray(32_000)))
        val dataAt = bytes.size - 32_000
        val probe = NativeNarrationEncodedProbe()
        probe.offer(bytes.copyOfRange(0, dataAt))
        assertFalse(probe.ready)
        probe.offer(bytes.copyOfRange(dataAt, dataAt + 1))
        assertFalse(probe.ready)
        probe.offer(bytes.copyOfRange(dataAt + 1, dataAt + 2))
        assertTrue(probe.ready)
        assertThrows(IllegalArgumentException::class.java) { probe.finish() }
        probe.offer(bytes.copyOfRange(dataAt + 2, bytes.size)); probe.finish()
        assertEquals(1000L, probe.durationMs)
    }

    @Test fun malformedUnsupportedAndTruncatedContainersKeepTheFullFileFallback() {
        val fmt = chunk("fmt ", format())
        val data = chunk("data", ByteArray(32_000))
        val valid = riff(fmt, data)
        val malformed = listOf(
            riff(data, fmt), riff(fmt, fmt, data), riff(fmt, data, data),
            riff(chunk("fmt ", format(16, encoding = 6)), data),
            riff(fmt, chunk("data", ByteArray(3))),
            valid.copyOf().also { it[28] = 1 }, // Incorrect byte rate.
            valid.copyOf().also { it[4] = (it[4] - 1).toByte() }, // Declared RIFF boundary cuts data.
            valid + byteArrayOf(0),
            riff(chunk("fmt ", format(extensible = true).also { it[26] = 1 }), data),
        )
        malformed.forEach { bytes ->
            assertThrows(IllegalArgumentException::class.java) {
                NativeNarrationEncodedProbe().also { it.offer(bytes); it.finish() }
            }
        }
        for (length in listOf(4, 11, 20, 43, valid.size - 1)) {
            assertThrows(IllegalArgumentException::class.java) {
                NativeNarrationEncodedProbe().also { it.offer(valid.copyOf(length)); it.finish() }
            }
        }
    }

    @Test fun wavSpoolKeepsOriginalBytesAndHidesDurationUntilValidatedEof() {
        val root = Files.createTempDirectory("wav-spool-").toFile()
        var published = 0
        val stream = NativeNarrationEncodedStream(File(root, "stream.part"), firstAudio = { published++ })
        try {
            val bytes = riff(chunk("fmt ", format()), chunk("data", ByteArray(32_000)))
            val split = bytes.size / 2
            stream.offer(bytes.copyOfRange(0, split))
            assertEquals(1, published); assertTrue(stream.hasAudio); assertEquals("audio/wav", stream.mimeType)
            assertEquals(0L, stream.durationMs)
            val header = ByteArray(44)
            assertEquals(44, stream.readAt(0, header, 0, 44))
            assertArrayEquals(bytes.copyOf(44), header)
            stream.offer(bytes.copyOfRange(split, bytes.size)); stream.finish()
            assertFalse(stream.failed); assertEquals(1000L, stream.durationMs); assertEquals(1, published)
            assertArrayEquals(bytes, stream.file.readBytes())
            assertEquals(1000L, NativeNarrationWavProbe.duration(stream.file))
            assertEquals(0L, NativeNarrationWavProbe.duration(stream.file) { true })
        } finally { stream.close(); root.deleteRecursively() }
    }
}
