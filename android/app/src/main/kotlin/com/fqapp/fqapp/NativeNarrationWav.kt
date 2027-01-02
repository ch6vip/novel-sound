package com.fqapp.fqapp

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Mirrors isSystemTtsWav for the independent service. Never allocate the whole clip. */
internal fun validNarrationWav(file: File): Boolean = try {
    RandomAccessFile(file, "r").use { input ->
        val length = input.length()
        if (length !in 45L..NativeNarrationAudio.LIMIT) return false
        val bytes = ByteArray(8192)
        val data = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        fun u16(at: Int) = data.getShort(at).toInt() and 0xffff
        fun u32(at: Int) = data.getInt(at).toLong() and 0xffffffffL
        fun tag(at: Int) = String(bytes, at, 4, Charsets.US_ASCII)
        input.readFully(bytes, 0, 12)
        val limit = u32(4) + 8
        if (tag(0) != "RIFF" || tag(8) != "WAVE" || limit !in 45L..length) return false
        var frame = 0
        var silence: Byte = 0
        var offset = 12L
        while (offset + 8 <= limit) {
            input.seek(offset)
            input.readFully(bytes, 0, 8)
            val size = u32(4)
            offset += 8
            if (size > limit - offset) return false
            when (tag(0)) {
                "fmt " -> {
                    if (size < 16) return false
                    input.readFully(bytes, 0, minOf(40L, size).toInt())
                    var format = u16(0).toLong()
                    val channels = u16(2)
                    val rate = u32(4)
                    val bits = u16(14)
                    if (format == 0xfffeL) {
                        if (size < 40 || u16(16) < 22 || 18 + u16(16) > size || u16(18) > bits ||
                            u32(28) != 0x00100000L || u32(32) != 0xaa000080L || u32(36) != 0x719b3800L) return false
                        format = u32(24)
                    }
                    if (channels == 0 || rate == 0L) return false
                    when (format) {
                        1L -> if (bits !in setOf(8, 16, 24, 32)) return false
                        3L -> if (bits != 32) return false
                        else -> return false
                    }
                    frame = channels * (bits / 8)
                    if (u16(12) != frame || u32(8) != rate * frame) return false
                    silence = if (bits == 8) 0x80.toByte() else 0
                }
                "data" -> {
                    if (frame == 0 || size < frame || size % frame != 0L) return false
                    var remaining = size
                    while (remaining > 0L) {
                        val count = minOf(bytes.size.toLong(), remaining).toInt()
                        input.readFully(bytes, 0, count)
                        for (i in 0 until count) if (bytes[i] != silence) return true
                        remaining -= count
                    }
                    return false
                }
            }
            offset += size + (size and 1L)
        }
        false
    }
} catch (_: IOException) {
    // The OS can evict a cache file at any point.
    false
}
