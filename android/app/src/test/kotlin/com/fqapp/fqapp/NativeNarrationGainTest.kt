package com.fqapp.fqapp

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationGainTest {
    private fun gain(amplitude: Short): Float {
        val samples = 2000
        val data = ByteBuffer.allocate(44 + samples * 2).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()); putInt(36 + samples * 2); put("WAVEfmt ".toByteArray())
            putInt(16); putShort(1); putShort(1); putInt(16000); putInt(32000)
            putShort(2); putShort(16); put("data".toByteArray()); putInt(samples * 2)
            repeat(samples) { putShort(amplitude) }
        }
        val file = File.createTempFile("speech-gain-", ".wav")
        try { file.writeBytes(data.array()); return nativeNarrationGain(file) }
        finally { file.delete() }
    }
    @Test fun loudSpeechUsesSameConservativeAttenuationAsDart() {
        assertEquals(.35f, gain(30000), .0001f)
    }
    @Test fun silenceAndQuietSpeechAreNeverBoosted() {
        assertEquals(1f, gain(0), 0f)
        assertEquals(1f, gain(100), 0f)
    }
}
