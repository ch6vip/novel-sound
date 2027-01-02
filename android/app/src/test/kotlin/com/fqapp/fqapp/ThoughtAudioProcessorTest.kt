package com.fqapp.fqapp

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.sin
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

@androidx.annotation.OptIn(UnstableApi::class)
class ThoughtAudioProcessorTest {
    @Test fun nativeQueueCanChangeVoiceGainAndThoughtSpeedBetweenFlushedItems() {
        val processor = ThoughtAudioProcessor(1f, false, loudnessProtection = true)
        processor.configure(AudioProcessor.AudioFormat(24000, 2, C.ENCODING_PCM_16BIT))
        processor.flush()
        val quiet = ShortArray(4096) { 1000 }
        assertTrue(collectProtected(processor, quiet, 768).all { it.toInt() == 1000 })
        processor.speed = 2f
        processor.volumeGain = .1f
        processor.flush()
        assertTrue(collectProtected(processor, quiet, 768).all { it.toInt() == 100 })
        processor.enabled = true
        processor.volumeGain = 1f
        processor.flush()
        val input = ShortArray(24000) { (16000 * sin((it / 2) * .12)).toInt().toShort() }
        val changed = collectProtected(processor, input, 768)
        assertEquals(input.size, changed.size)
        assertFalse(protectedOutput(input, 768, thought = true).contentEquals(changed))
    }
    private fun protectedOutput(input: ShortArray, chunkSamples: Int, gain: Float = 1f, thought: Boolean = false): ShortArray {
        val processor = ThoughtAudioProcessor(1f, thought, loudnessProtection = true, volumeGain = gain)
        processor.configure(AudioProcessor.AudioFormat(24000, 2, C.ENCODING_PCM_16BIT))
        processor.flush()
        return collectProtected(processor, input, chunkSamples)
    }

    private fun collectProtected(processor: ThoughtAudioProcessor, input: ShortArray, chunkSamples: Int): ShortArray {
        val samples = mutableListOf<Short>()
        fun collect() {
            val output = processor.output.order(ByteOrder.nativeOrder())
            while (output.remaining() >= 2) samples.add(output.short)
        }
        for (start in input.indices step chunkSamples) {
            val end = minOf(start + chunkSamples, input.size)
            val buffer = ByteBuffer.allocateDirect((end - start) * 2).order(ByteOrder.nativeOrder())
            for (index in start until end) buffer.putShort(input[index])
            buffer.flip()
            processor.queueInput(buffer)
            assertFalse(buffer.hasRemaining())
            collect()
        }
        processor.queueEndOfStream()
        collect()
        assertTrue(processor.isEnded)
        return samples.toShortArray()
    }

    private fun run(input: ShortArray, speed: Float, enabled: Boolean, disableAt: Int? = null): ShortArray {
        val processor = ThoughtAudioProcessor(speed, enabled)
        val format = AudioProcessor.AudioFormat(24000, 2, C.ENCODING_PCM_16BIT)
        assertEquals(format, processor.configure(format))
        processor.flush()
        val samples = mutableListOf<Short>()
        fun collect() {
            val output = processor.output.order(ByteOrder.nativeOrder())
            while (output.remaining() > 0) samples.add(output.short)
        }
        for (start in input.indices step 768) {
            if (disableAt != null && start >= disableAt) processor.enabled = false
            val end = minOf(start + 768, input.size)
            val buffer = ByteBuffer.allocateDirect((end - start) * 2).order(ByteOrder.nativeOrder())
            for (i in start until end) buffer.putShort(input[i])
            buffer.flip()
            processor.queueInput(buffer)
            assertFalse(buffer.hasRemaining())
            collect()
        }
        processor.queueEndOfStream()
        collect()
        assertTrue(processor.isEnded)
        processor.reset()
        return samples.toShortArray()
    }

    @Test fun thoughtChangesAudioButKeepsTimingAndDryPath() {
        val input = ShortArray(24000) { (16000 * sin((it / 2) * 0.12)).toInt().toShort() }
        for (speed in listOf(0.5f, 1f, 5f)) {
            val wet = run(input, speed, true)
            assertEquals(input.size, wet.size)
            assertFalse(input.contentEquals(wet))
            assertArrayEquals(input, run(input, speed, false))
            val switched = run(input, speed, true, disableAt = 7680)
            assertEquals(input.size, switched.size)
            assertArrayEquals(input.copyOfRange(7680, input.size), switched.copyOfRange(7680, input.size))
        }
    }

    @Test fun shortUtteranceDrainsWithoutLeakingIntoNextPlayer() {
        val impulse = ShortArray(200) { if (it < 2) 16000 else 0 }
        assertEquals(impulse.size, run(impulse, 1f, true).size)
        val silence = ShortArray(4096)
        assertArrayEquals(silence, run(silence, 1f, true))
    }

    @Test fun protectionIsChunkInvariantAndLinksStereoGain() {
        val input = ShortArray(24000) { index ->
            val left = (30000 * sin((index / 2) * 0.12)).toInt()
            (if (index % 2 == 0) left else left / 2).toShort()
        }
        val output = protectedOutput(input, 768, gain = 2f)
        assertEquals(input.size, output.size)
        assertArrayEquals(output, protectedOutput(input, 2048, gain = 2f))
        assertTrue(output.all { kotlin.math.abs(it.toInt()) <= 21299 })
        for (index in output.indices step 2) {
            if (kotlin.math.abs(input[index].toInt()) > 1000) {
                assertEquals(output[index].toInt() / 2.0, output[index + 1].toDouble(), 2.0)
            }
        }
    }

    @Test fun ngVolumeGainSupportsAmplificationAndAttenuation() {
        val input = ShortArray(4096) { 1000 }
        val amplified = protectedOutput(input, 768, gain = 2f)
        val attenuated = protectedOutput(input, 768, gain = 0.1f)
        assertTrue(amplified.all { it.toInt() == 2000 })
        assertTrue(attenuated.all { it.toInt() == 100 })
    }

    @Test fun measuredLufsAttenuationIsAppliedToTheWholeItem() {
        val processor = ThoughtAudioProcessor(1f, false, loudnessProtection = true, sourceLufs = -7.6)
        processor.configure(AudioProcessor.AudioFormat(24000, 2, C.ENCODING_PCM_16BIT))
        processor.flush()
        val output = collectProtected(processor, ShortArray(4096) { 1000 }, 768)
        assertTrue(output.all { it.toInt() in 315..317 })
    }

    @Test fun flushResetsThoughtTailAndDynamicsBeforeNextItem() {
        val processor = ThoughtAudioProcessor(1f, true, loudnessProtection = true, volumeGain = 2f)
        processor.configure(AudioProcessor.AudioFormat(24000, 2, C.ENCODING_PCM_16BIT))
        processor.flush()
        val impulse = ShortArray(4096) { if (it < 2) 30000 else 0 }
        collectProtected(processor, impulse, 768)
        processor.flush()
        val silence = ShortArray(4096)
        assertArrayEquals(silence, collectProtected(processor, silence, 768))
    }
}
