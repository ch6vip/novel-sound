package com.fqapp.fqapp

import java.io.File
import java.io.IOException

/** Incremental RIFF/WAVE validation without retaining PCM or metadata chunks. */
internal class NativeNarrationWavProbe {
    private enum class State { RIFF, CHUNK, FORMAT, DATA, SKIP, PAD, DONE }
    private var state = State.RIFF
    private val header = ByteArray(40)
    private var headerSize = 0
    private var consumed = 0L
    private var total = 0L
    private var remaining = 0L
    private var padded = false
    private var formatSeen = false
    private var dataSeen = false
    private var blockAlign = 0
    private var sampleRate = 0
    private var dataBytes = 0L
    val ready get() = formatSeen && dataBytes >= blockAlign && blockAlign > 0
    val durationMs get() = if (sampleRate > 0 && blockAlign > 0) dataBytes / blockAlign * 1000 / sampleRate else 0

    fun offer(bytes: ByteArray) {
        var at = 0
        while (at < bytes.size) {
            when (state) {
                State.RIFF, State.CHUNK, State.FORMAT -> {
                    val wanted = when (state) { State.RIFF -> 12; State.CHUNK -> 8; else -> remaining.toInt() }
                    val count = minOf(wanted - headerSize, bytes.size - at)
                    bytes.copyInto(header, headerSize, at, at + count)
                    at += count; headerSize += count; consumed += count
                    if (headerSize != wanted) continue
                    when (state) {
                        State.RIFF -> {
                            require(tag("RIFF") && tag("WAVE", 8)) { "朗读 WAV 文件头无效" }
                            total = uint(4) + 8
                            require(total in 44..MAX_BYTES) { "朗读 WAV 长度无效或超过限制" }
                            nextChunk()
                        }
                        State.CHUNK -> {
                            remaining = uint(4)
                            padded = remaining and 1L != 0L
                            require(remaining + (if (padded) 1 else 0) <= total - consumed) { "朗读 WAV 区块超过文件边界" }
                            state = when {
                                tag("fmt ") -> {
                                    require(!formatSeen && !dataSeen && remaining in listOf(16L, 18L, 40L))
                                    State.FORMAT
                                }
                                tag("data") -> {
                                    require(formatSeen && !dataSeen && remaining % blockAlign == 0L)
                                    dataSeen = true
                                    State.DATA
                                }
                                else -> State.SKIP
                            }
                            headerSize = 0
                            if (remaining == 0L) endBody()
                        }
                        State.FORMAT -> {
                            readFormat(wanted)
                            remaining = 0
                            endBody()
                        }
                        else -> error("Unexpected WAV header state")
                    }
                }
                State.DATA, State.SKIP -> {
                    val count = minOf(remaining, (bytes.size - at).toLong()).toInt()
                    if (state == State.DATA) dataBytes += count
                    consumed += count; at += count; remaining -= count
                    if (remaining == 0L) endBody()
                }
                State.PAD -> { at++; consumed++; nextChunk() }
                State.DONE -> throw IllegalArgumentException("朗读 WAV 文件存在额外数据")
            }
        }
    }

    fun finish() { require(ready && dataSeen && state == State.DONE && consumed == total) { "朗读 WAV 音频不完整" } }

    private fun endBody() {
        if (padded) state = State.PAD else nextChunk()
    }

    private fun nextChunk() {
        headerSize = 0
        require(consumed <= total)
        state = if (consumed == total) State.DONE else {
            require(total - consumed >= 8) { "朗读 WAV 区块头不完整" }
            State.CHUNK
        }
    }

    private fun readFormat(length: Int) {
        var encoding = ushort(0)
        val channels = ushort(2)
        sampleRate = uint(4).toInt()
        val byteRate = uint(8)
        blockAlign = ushort(12)
        val bits = ushort(14)
        if (encoding == 0xfffe) {
            require(length == 40 && ushort(16) == 22 && ushort(18) in 1..bits)
            require((26 until 40).all { header[it] == SUBFORMAT_SUFFIX[it - 26] })
            encoding = ushort(24)
        } else require(length == 16 || length == 18 && ushort(16) == 0)
        require(channels in 1..2 && sampleRate in 8_000..192_000 &&
            (encoding == 1 && bits in listOf(8, 16, 24, 32) || encoding == 3 && bits == 32) &&
            blockAlign == channels * bits / 8 && byteRate == sampleRate.toLong() * blockAlign) { "增长播放不支持该 WAV 编码" }
        formatSeen = true
    }

    private fun ushort(at: Int) = (header[at].toInt() and 255) or ((header[at + 1].toInt() and 255) shl 8)
    private fun uint(at: Int) = (0..3).fold(0L) { value, i -> value or ((header[at + i].toLong() and 255) shl (i * 8)) }
    private fun tag(value: String, at: Int = 0) = value.indices.all { header[at + it].toInt() and 255 == value[it].code }
    companion object {
        private const val MAX_BYTES = 20L * 1024 * 1024
        private val SUBFORMAT_SUFFIX = byteArrayOf(0, 0, 0, 0, 0x10, 0, 0x80.toByte(), 0, 0, 0xaa.toByte(), 0, 0x38, 0x9b.toByte(), 0x71)
        fun duration(file: File, cancelled: () -> Boolean = { false }): Long {
            return try {
                val probe = NativeNarrationWavProbe()
                file.inputStream().buffered().use { input ->
                    val bytes = ByteArray(8192)
                    while (true) {
                        if (cancelled()) return 0
                        val count = input.read(bytes)
                        if (count < 0) break
                        probe.offer(bytes.copyOf(count))
                    }
                }
                probe.finish()
                probe.durationMs
            } catch (_: IOException) { 0 } catch (_: IllegalArgumentException) { 0 }
        }
    }
}
