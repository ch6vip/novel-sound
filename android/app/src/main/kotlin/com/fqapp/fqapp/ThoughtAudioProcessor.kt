package com.fqapp.fqapp

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import com.fqapp.fqapp.readaloud.TtsThoughtEffect
import com.fqapp.fqapp.readaloud.TtsLoudnessDynamics
import com.fqapp.fqapp.readaloud.TtsLoudnessPolicy
import java.nio.ByteBuffer
import kotlin.math.abs
import kotlin.math.roundToInt

/** One processor per narration item. Seek/stream flushes reset effect and dynamics. */
@androidx.annotation.OptIn(UnstableApi::class)
internal class ThoughtAudioProcessor(
    @Volatile var speed: Float,
    @Volatile var enabled: Boolean,
    private val loudnessProtection: Boolean = false,
    @Volatile var volumeGain: Float = 1f,
    @Volatile var sourceLufs: Double? = null,
) :
    BaseAudioProcessor() {
    private var effect: TtsThoughtEffect? = null
    private var dynamics: TtsLoudnessDynamics? = null
    private val gain get() = volumeGain.takeIf { it.isFinite() }?.coerceIn(0.1f, 2f) ?: 1f
    private val loudnessGain get() = TtsLoudnessPolicy.gain(sourceLufs)

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat =
        if (inputAudioFormat.encoding == C.ENCODING_PCM_16BIT) inputAudioFormat
        else if (loudnessProtection) throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
        else AudioProcessor.AudioFormat.NOT_SET

    override fun queueInput(inputBuffer: ByteBuffer) {
        if (!inputBuffer.hasRemaining()) return
        // ExoPlayer supplies full frames. Consume an invalid tail as upstream
        // does so neither a truncated stereo frame nor an odd byte can stall.
        val complete = inputBuffer.remaining() / inputAudioFormat.bytesPerFrame * inputAudioFormat.bytesPerFrame
        if (complete != inputBuffer.remaining()) {
            val frames = inputBuffer.duplicate().order(inputBuffer.order())
            frames.limit(frames.position() + complete)
            processFrames(frames)
            inputBuffer.position(inputBuffer.limit())
            return
        }
        processFrames(inputBuffer)
    }

    private fun processFrames(inputBuffer: ByteBuffer) {
        if (!inputBuffer.hasRemaining()) return
        val out = replaceOutputBuffer(inputBuffer.remaining() + (effect?.pendingBytes ?: 0))
        val appliedGain = gain * if (loudnessProtection) loudnessGain else 1f
        if (enabled) {
            val processor = effect ?: TtsThoughtEffect(
                inputAudioFormat.sampleRate, inputAudioFormat.channelCount, speed
            ).also { effect = it }
            processor.process(inputBuffer, out, appliedGain)
            protect(out)
        } else {
            effect?.finish(out, appliedGain)
            effect = null
            if (loudnessProtection) {
                protect(out)
                val processor = dynamics ?: TtsLoudnessDynamics(inputAudioFormat.sampleRate).also { dynamics = it }
                val channels = inputAudioFormat.channelCount
                while (inputBuffer.hasRemaining()) {
                    val offset = inputBuffer.position()
                    var peak = 0f
                    repeat(channels) { channel ->
                        peak = maxOf(peak, abs(inputBuffer.getShort(offset + channel * 2) / 32768f * appliedGain))
                    }
                    val attenuation = processor.frameGain(peak)
                    repeat(channels) { out.putShort(processor.pcm(inputBuffer.short / 32768f * appliedGain, attenuation)) }
                }
            } else if (abs(appliedGain - 1f) < 0.0001f) out.put(inputBuffer)
            else while (inputBuffer.hasRemaining()) {
                out.putShort((inputBuffer.short * appliedGain).roundToInt().coerceIn(-32768, 32767).toShort())
            }
        }
        out.flip()
    }

    override fun isEnded(): Boolean = super.isEnded() && effect == null

    override fun getOutput(): ByteBuffer {
        val last = effect
        if (last != null && super.isEnded()) {
            val out = replaceOutputBuffer(last.pendingBytes)
            last.finish(out, gain * if (loudnessProtection) loudnessGain else 1f)
            protect(out)
            out.flip()
            effect = null
        }
        return super.getOutput()
    }

    private fun protect(output: ByteBuffer) {
        if (!loudnessProtection || output.position() == 0) return
        val processor = dynamics ?: TtsLoudnessDynamics(inputAudioFormat.sampleRate).also { dynamics = it }
        val channels = inputAudioFormat.channelCount
        var offset = 0
        while (offset + channels * 2 <= output.position()) {
            var peak = 0f
            repeat(channels) { channel -> peak = maxOf(peak, abs(output.getShort(offset + channel * 2) / 32768f)) }
            val attenuation = processor.frameGain(peak)
            repeat(channels) { channel ->
                val position = offset + channel * 2
                output.putShort(position, processor.pcm(output.getShort(position) / 32768f, attenuation))
            }
            offset += channels * 2
        }
    }

    override fun onFlush() { effect = null; dynamics = null }
    override fun onReset() { effect = null; dynamics = null }
}
