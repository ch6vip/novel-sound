package com.fqapp.fqapp

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.sqrt

/** Same conservative PCM16 attenuation as systemTtsWavGain. Never boosts speech. */
internal fun nativeNarrationGain(file: File): Float {
    if (file.length() !in 44..(20L * 1024 * 1024)) return 1f
    val bytes = file.readBytes()
    fun tag(start: Int) = String(bytes, start, 4, Charsets.US_ASCII)
    if (tag(0) != "RIFF" || tag(8) != "WAVE") return 1f
    val data = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
    var pcm16 = false
    var sum = 0.0
    var samples = 0
    var offset = 12
    while (offset + 8 <= bytes.size) {
        val kind = tag(offset)
        val length = data.getInt(offset + 4).toLong() and 0xffffffffL
        val start = offset + 8
        if (length > bytes.size - start) return 1f
        if (kind == "fmt " && length >= 16) {
            pcm16 = data.getShort(start).toInt() == 1 && data.getShort(start + 14).toInt() == 16
        } else if (kind == "data" && pcm16) {
            var i = start
            while (i + 1 < start + length) {
                val sample = data.getShort(i).toDouble() / 32768
                if (abs(sample) >= .005) { sum += sample * sample; samples++ }
                i += 2
            }
        }
        offset = start + length.toInt() + (length.toInt() and 1)
    }
    return if (samples < 1600) 1f else (.12 / sqrt(sum / samples)).coerceIn(.35, 1.0).toFloat()
}
