package com.fqapp.fqapp

import java.io.File
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationFlacProbeTest {
    private fun fixture(): ByteArray {
        val path = "src/androidTest/assets/read_aloud_encoded/tone.flac"
        return listOf(File(path), File("app/$path"), File("android/app/$path"))
            .first { it.isFile }.readBytes()
    }

    @Test fun completeFramesAreRecognizedAcrossNetworkAndSingleByteFragments() {
        val bytes = fixture()
        for (chunk in listOf(1, 97, 8192)) {
            val probe = NativeNarrationEncodedProbe()
            var at = 0
            while (at < bytes.size) {
                val end = minOf(at + chunk, bytes.size)
                probe.offer(bytes.copyOfRange(at, end)); at = end
            }
            probe.finish()
            assertTrue(probe.ready)
            assertEquals("audio/flac", probe.mimeType)
            assertEquals(6000L, probe.durationMs)
        }
    }

    @Test fun completeFramesStartPlaybackBeforeTheFinalFifthArrives() {
        val bytes = fixture()
        val split = bytes.size * 4 / 5
        val probe = NativeNarrationEncodedProbe()
        probe.offer(bytes.copyOfRange(0, split))
        assertTrue(probe.ready)
        assertTrue(probe.durationMs in 250..5999)
        probe.offer(bytes.copyOfRange(split, bytes.size))
        probe.finish()
        assertEquals(6000L, probe.durationMs)
    }

    @Test fun truncatedAndDamagedFramesCannotBecomeCompleteCacheEntries() {
        val bytes = fixture()
        for (bad in listOf(bytes.copyOf(bytes.size-1), bytes.copyOf().also { it[it.lastIndex] = (it.last().toInt() xor 1).toByte() })) {
            val probe = NativeNarrationEncodedProbe()
            probe.offer(bad)
            assertThrows(IllegalArgumentException::class.java) { probe.finish() }
        }
    }

    @Test fun streamInfoOnlyCannotTriggerPlaybackAndOversizedMetadataIsRejected() {
        val bytes = fixture()
        val probe = NativeNarrationEncodedProbe()
        probe.offer(bytes.copyOf(42))
        assertFalse(probe.ready)
        assertThrows(IllegalArgumentException::class.java) { probe.finish() }
        val oversized = bytes.copyOf(46).also { it[42] = 1; it[43] = 2; it[44] = 0; it[45] = 0 }
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationEncodedProbe().offer(oversized) }
    }

    @Test fun headerCorruptionAndUnsupportedSampleParametersFallBack() {
        val bytes = fixture()
        val stereo = bytes.copyOf().also { it[20] = (it[20].toInt() or 14).toByte() }
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationEncodedProbe().offer(stereo) }
        val damaged = bytes.copyOf().also { data ->
            var at = 4
            while (data[at].toInt() and 128 == 0) {
                val size = ((data[at+1].toInt() and 255) shl 16) or ((data[at+2].toInt() and 255) shl 8) or (data[at+3].toInt() and 255)
                at += 4 + size
            }
            val size = ((data[at+1].toInt() and 255) shl 16) or ((data[at+2].toInt() and 255) shl 8) or (data[at+3].toInt() and 255)
            at += 4 + size
            data[at+5] = (data[at+5].toInt() xor 1).toByte()
        }
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationEncodedProbe().offer(damaged) }
    }
}
