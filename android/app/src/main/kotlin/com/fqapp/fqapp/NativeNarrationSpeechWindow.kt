// SPDX-License-Identifier: GPL-3.0-or-later
// Ported from Legado NG 18f1160b ReadAloudSpeechTiming, with bounded PCM input.
package com.fqapp.fqapp

import kotlin.math.abs
import kotlin.math.roundToInt

internal data class NativeNarrationPause(val startMs: Int, val endMs: Int) {
    val length get() = endMs - startMs
}

internal class NativeNarrationSpeechWindow(
    val durationMs: Int,
    val firstMs: Int,
    val lastMs: Int,
    val pauses: List<NativeNarrationPause>,
) {
    fun toMap(): Map<String, Any> = mapOf("durationMs" to durationMs, "firstMs" to firstMs,
        "lastMs" to lastMs, "pauses" to pauses.map { listOf(it.startMs, it.endMs) })

    fun align(text: String, offsets: IntArray): IntArray? {
        val voiced = lastMs - firstMs - pauses.sumOf { it.length }
        if (offsets.isEmpty() || voiced < offsets.size) return null
        val boundaries = (1 until offsets.size).filter { index ->
            val before = offsets[index - 1]
            val after = before + Character.charCount(text.codePointAt(before))
            (after until offsets[index]).any { text[it] in "，。！？、；：…—,.!?;:\n" }
        }
        val starts = IntArray(offsets.size)
        var left = 0
        var time = 0
        fun fillTo(right: Int, end: Int) {
            for (i in left until right) starts[i] = time + ((end - time).toLong() * (i - left) / (right - left)).toInt()
            left = right; time = end
        }
        val average = voiced.toDouble() / offsets.size
        val pauseTimes = IntArray(pauses.size)
        var removed = firstMs
        pauses.forEachIndexed { i, pause ->
            val at = pause.startMs - removed
            pauseTimes[i] = at
            removed += pause.length
            if (pause.length < 130 || boundaries.isEmpty()) return@forEachIndexed
            val expected = at.toDouble() * offsets.size / voiced
            val insertion = boundaries.binarySearch(expected.roundToInt()).let { if (it < 0) -it - 1 else it }
            val next = (insertion - 1..insertion + 1).mapNotNull { boundaries.getOrNull(it) }
                .filter { it > left }.minByOrNull { abs(it - expected) } ?: return@forEachIndexed
            val span = (at - time).toDouble() / (next - left)
            if (abs(next - expected) <= 4 && abs(next - expected) * average <= 750 &&
                span in average * .55..average * 1.8 && (voiced - at) >= (offsets.size - next) * average * .5) fillTo(next, at)
        }
        fillTo(offsets.size, voiced)
        var p = 0
        var shift = firstMs
        for (i in starts.indices) {
            while (p < pauses.size && starts[i] >= pauseTimes[p]) shift += pauses[p++].length
            starts[i] += shift
        }
        return starts
    }
}

/** Ten-millisecond energy frames share the existing loudness decoder. */
internal class NativeNarrationSpeechMeter(private val rate: Int, private val channels: Int) {
    private val frames = ArrayList<Double>()
    private val frameEnds = ArrayList<Long>()
    private var samples = 0
    private var energy = 0.0
    private var channelSamples = 0
    private var channelEnergy = 0.0
    private var sampleFrames = 0L
    init { require(rate in 8000..384000 && channels in 1..8) }
    fun sample(value: Double) {
        if (frames.size >= 12000) return
        channelEnergy += value * value
        if (++channelSamples < channels) return
        energy += channelEnergy; samples += channels
        channelSamples = 0; channelEnergy = 0.0; sampleFrames++
        // Cumulative boundaries distribute fractional samples across bins and
        // never split an interleaved channel frame.
        val boundary = (rate.toLong() * (frames.size + 1) + 99) / 100
        if (sampleFrames >= boundary) emitFrame()
    }
    private fun emitFrame() {
        frames.add(energy / samples); frameEnds.add(sampleFrames)
        samples = 0; energy = 0.0
    }
    fun finish(): NativeNarrationSpeechWindow? {
        if (samples > 0 && frames.size < 12000) emitFrame()
        if (frames.size < 6 || frames.size >= 12000) return null
        fun time(index: Int): Int = if (index == 0) 0 else (frameEnds[index - 1] * 1000 / rate).toInt()
        val reference = frames.sorted()[frames.size * 95 / 100]
        if (reference < 1e-8) return null
        val threshold = (reference * .0025).coerceIn(1e-9, .00016)
        var first = 0
        var last = frames.size
        val pauses = ArrayList<NativeNarrationPause>()
        var i = 0
        while (i < frames.size) {
            if (frames[i] >= threshold) { i++; continue }
            val from = i
            while (i < frames.size && frames[i] < threshold) i++
            when {
                from == 0 -> first = (i - 2).coerceAtLeast(0)
                i == frames.size -> last = (from + 2).coerceAtMost(frames.size)
                i - from >= 10 -> pauses.add(NativeNarrationPause(time(from + 2), time(i - 2)))
            }
        }
        return NativeNarrationSpeechWindow(time(frames.size), time(first), time(last), pauses)
    }
}
