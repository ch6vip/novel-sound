package com.fqapp.fqapp

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeNarrationWavTest {
    private fun wave(format: Int = 1, bits: Int = 16, length: Int = 4, extended: Boolean = false): ByteBuffer {
        val frame = bits / 8
        val extra = if (extended) 24 else 0
        return ByteBuffer.allocate(44 + extra + length).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()); putInt(capacity() - 8); put("WAVEfmt ".toByteArray())
            putInt(16 + extra); putShort((if (extended) 0xfffe else format).toShort()); putShort(1)
            putInt(16000); putInt(16000 * frame); putShort(frame.toShort()); putShort(bits.toShort())
            if (extended) {
                putShort(22); putShort(bits.toShort()); putInt(1)
                putInt(format); putInt(0x00100000); putInt(0xaa000080.toInt()); putInt(0x719b3800)
            }
            put("data".toByteArray()); putInt(length)
            repeat(length) { put(if (bits == 8) 0x80.toByte() else 0) }
            put(capacity() - 1, 1)
        }
    }

    private fun valid(bytes: ByteBuffer): Boolean {
        val file = File.createTempFile("native-wave-", ".wav")
        try {
            file.writeBytes(bytes.array())
            return validNarrationWav(file)
        } finally { file.delete() }
    }

    @Test fun acceptsQuietPcmAndFloatEvenAfterLongSilence() {
        assertTrue(valid(wave(length = 16386)))
        assertTrue(valid(wave(bits = 8)))
        assertTrue(valid(wave(3, 32)))
        assertTrue(valid(wave(extended = true)))
        assertTrue(valid(wave(3, 32, extended = true)))
    }

    @Test fun rejectsEmptySilentTruncatedOrInconsistentData() {
        assertFalse(valid(ByteBuffer.allocate(44)))
        assertFalse(valid(wave().put(47, 0)))
        assertFalse(valid(wave(bits = 8).put(47, 0x80.toByte())))
        assertFalse(valid(wave().putInt(4, -1)))
        assertFalse(valid(wave().putInt(40, -1)))
        assertFalse(valid(wave().putInt(28, 0)))
        assertFalse(valid(wave(length = 3)))
        assertFalse(valid(wave(format = 2)))
        val missing = File.createTempFile("missing-native-", ".wav")
        missing.delete()
        assertFalse(validNarrationWav(missing))
    }

    @Test fun validatesFullExtendedGuidAndExtraSize() {
        assertFalse(valid(wave(extended = true).putShort(36, 23)))
        assertFalse(valid(wave(extended = true).putShort(38, 17)))
        assertFalse(valid(wave(extended = true).putInt(44, 0x10001)))
        assertFalse(valid(wave(extended = true).putInt(56, 0)))
    }
}
