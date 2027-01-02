package com.fqapp.fqapp

import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorInput
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.ForwardingExtractorInput
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.TrackOutput
import androidx.media3.extractor.flac.FlacExtractor

/** One deferred refill is earned only by a complete frame being emitted. */
internal class NativeNarrationFlacReadGate {
    private var frameEmitted = false
    fun frameOutput() { frameEmitted = true }
    fun take(): Boolean = frameEmitted.also { frameEmitted = false }
}

/** Keep Media3's FLAC parser and decoder, while draining its existing input
 * before waiting for the next network chunk. Media3 1.4.1 otherwise refills
 * its 32 KiB buffer before extracting each already-buffered frame. */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal class NativeNarrationFlacExtractor(
    private val stream: NativeNarrationGrowingStream,
    private val delegate: Extractor = FlacExtractor(),
) : Extractor by delegate {
    private val gate = NativeNarrationFlacReadGate()

    override fun init(output: ExtractorOutput) {
        delegate.init(object : ExtractorOutput {
            override fun track(id: Int, type: Int): TrackOutput {
                val target = output.track(id, type)
                return object : TrackOutput by target {
                    override fun sampleMetadata(timeUs: Long, flags: Int, size: Int, offset: Int,
                        cryptoData: TrackOutput.CryptoData?) {
                        gate.frameOutput()
                        target.sampleMetadata(timeUs, flags, size, offset, cryptoData)
                    }
                }
            }
            override fun endTracks() = output.endTracks()
            override fun seekMap(seekMap: SeekMap) = output.seekMap(seekMap)
        })
    }

    override fun read(input: ExtractorInput, seekPosition: PositionHolder): Int {
        var drainAllowed = gate.take()
        return delegate.read(object : ForwardingExtractorInput(input) {
            override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                // A zero read is local to this extractor adapter. The growing
                // data source continues to block at its real frontier and is
                // never given a synthetic EOF or fabricated audio bytes.
                if (drainAllowed && length in 1 until BUFFER_SIZE - HEADER_LOOKAHEAD &&
                    input.position >= stream.byteCount && !stream.failed) {
                    drainAllowed = false
                    return 0
                }
                drainAllowed = false
                return input.read(buffer, offset, length)
            }
        }, seekPosition)
    }

    override fun seek(position: Long, timeUs: Long) {
        gate.take()
        delegate.seek(position, timeUs)
    }

    companion object {
        private const val BUFFER_SIZE = 32768
        private const val HEADER_LOOKAHEAD = 16
    }
}
