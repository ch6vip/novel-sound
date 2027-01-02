package com.fqapp.fqapp

/** Native FLAC metadata and frame boundaries, with CRC8/CRC16 validation.
 * No decoder is started until two complete consecutive frames are observed. */
internal class NativeNarrationFlacProbe {
    private var pending = ByteArray(0)
    private var magic = false
    private var metadata = true
    private var info = false
    private var metadataBytes = 0
    private var sampleRate = 0
    private var channels = 0
    private var bits = 0
    private var maximumBlock = 0
    private var declaredSamples = 0L
    private var samples = 0L
    private var frames = 0L
    private var scan = 0
    private var current: Header? = null
    private var strategy: Boolean? = null
    private var prefixEnd = 0
    private var prefixCrc = 0
    val ready get() = frames >= 2
    val durationMs get() = if (sampleRate > 0) samples * 1000 / sampleRate else 0L
    private data class Header(val size: Int, val block: Int, val number: Long, val variable: Boolean)

    fun offer(bytes: ByteArray) {
        var at = 0
        while (at < bytes.size) {
            val count = minOf(bytes.size - at, LIMIT - pending.size)
            require(count > 0) { "FLAC 朗读帧或元数据超过限制" }
            pending += bytes.copyOfRange(at, at + count)
            at += count
            consume()
        }
    }

    private fun consume() {
        if (!magic) {
            if (pending.size < 4) return
            require(pending.copyOfRange(0,4).contentEquals("fLaC".toByteArray()))
            pending = pending.copyOfRange(4, pending.size); magic = true
        }
        while (metadata) {
            if (pending.size < 4) return
            val type = u(0) and 127
            val length = (u(1) shl 16) or (u(2) shl 8) or u(3)
            require(type != 127 && (info || type == 0) && (type != 0 || !info && length == 34))
            require(length + 4 <= LIMIT && metadataBytes + length + 4 <= LIMIT)
            if (pending.size < length + 4) return
            if (type == 0) {
                val minimum = word(4); maximumBlock = word(6)
                require(minimum in 16..65535 && maximumBlock in minimum..65535)
                sampleRate = (u(14) shl 12) or (u(15) shl 4) or (u(16) shr 4)
                channels = ((u(16) shr 1) and 7) + 1
                bits = (((u(16) and 1) shl 4) or (u(17) shr 4)) + 1
                declaredSamples = ((u(17).toLong() and 15) shl 32) or
                    (u(18).toLong() shl 24) or (u(19).toLong() shl 16) or
                    (u(20).toLong() shl 8) or u(21).toLong()
                require(sampleRate in 8000..192000 && channels in 1..2 && bits in 8..32)
                info = true
            }
            metadata = u(0) and 128 == 0
            metadataBytes += length + 4
            pending = pending.copyOfRange(length + 4, pending.size)
        }
        if (current == null) {
            val head = header(0) ?: return
            require(head.number == 0L)
            strategy = head.variable; current = head; scan = head.size + 2
        }
        while (scan + 6 <= pending.size) {
            if (u(scan) != 255 || u(scan + 1) and 254 != 248) {scan++;continue}
            val next = try { header(scan) } catch (_: IllegalArgumentException) {scan++;continue}
            if (next == null) return
            val previous = current!!
            val expected = if (previous.variable) samples + previous.block else frames + 1
            if (!checksum(scan)) {scan++;continue}
            require(next.number == expected && next.variable == strategy) { "FLAC 朗读帧顺序无效" }
            samples += previous.block; frames++
            require(declaredSamples == 0L || samples < declaredSamples)
            pending = pending.copyOfRange(scan, pending.size)
            prefixEnd = 0; prefixCrc = 0
            current = next; scan = next.size + 2
        }
    }

    fun finish() {
        consume()
        val last = current
        require(info && !metadata && last != null && pending.size >= last.size + 2 && checksum(pending.size)) {
            "FLAC 朗读音频帧不完整或校验失败"
        }
        samples += last!!.block; frames++
        require(declaredSamples == 0L || samples == declaredSamples)
        require(ready)
        pending = ByteArray(0); current = null
    }

    private fun header(at: Int): Header? {
        if (pending.size - at < 6) return null
        require(u(at) == 255 && u(at+1) and 254 == 248 && u(at+3) and 1 == 0)
        val variable = u(at+1) and 1 != 0
        val blockCode = u(at+2) shr 4; val rateCode = u(at+2) and 15
        val channelCode = u(at+3) shr 4; val sampleCode = (u(at+3) shr 1) and 7
        require(blockCode != 0 && rateCode != 15 && channelCode in 0..10 && sampleCode != 3)
        require((if (channelCode <= 7) channelCode + 1 else 2) == channels)
        val width = intArrayOf(bits,8,12,0,16,20,24,32)[sampleCode]
        require(width == bits)
        var cursor = at + 4
        val first = u(cursor++)
        val count = if (first < 128) 1 else Integer.numberOfLeadingZeros(first.inv() and 255) - 24
        require(if (first < 128) count == 1 else count in 2..7)
        if (pending.size - cursor < count - 1) return null
        var number = (first and (if (count == 1) 127 else 127 shr count)).toLong()
        repeat(count - 1) {
            val value = u(cursor++); require(value and 192 == 128)
            number = (number shl 6) or (value and 63).toLong()
        }
        require(count == 1 || number >= (if (count == 2) 128L else 1L shl (5 * count - 4)))
        require(number <= if (variable) 0xfffffffffL else 0x7fffffffL)
        val extra = (if (blockCode == 6) 1 else if (blockCode == 7) 2 else 0) +
            (if (rateCode == 12) 1 else if (rateCode in 13..14) 2 else 0)
        if (pending.size - cursor < extra + 1) return null
        val block = when (blockCode) {
            1 -> 192; in 2..5 -> 576 shl (blockCode - 2)
            6 -> u(cursor++) + 1
            7 -> word(cursor).also { cursor += 2 } + 1
            else -> 256 shl (blockCode - 8)
        }
        require(block <= maximumBlock)
        val hz = when(rateCode) {
            0 -> sampleRate
            12 -> u(cursor++) * 1000
            13 -> word(cursor).also { cursor += 2 }
            14 -> word(cursor).also { cursor += 2 } * 10
            else -> intArrayOf(0,88200,176400,192000,8000,16000,22050,24000,32000,44100,48000,96000)[rateCode]
        }
        require(hz == sampleRate && crc(at, cursor, 8, 7) == u(cursor))
        return Header(cursor + 1 - at, block, number, variable)
    }

    private fun checksum(end: Int): Boolean {
        if (end < 2) return false
        while (prefixEnd < end - 2) {
            prefixCrc = prefixCrc xor (u(prefixEnd++) shl 8)
            repeat(8) { prefixCrc = ((prefixCrc shl 1) xor if (prefixCrc and 0x8000 != 0) 0x8005 else 0) and 65535 }
        }
        return prefixCrc == word(end - 2)
    }
    private fun crc(start: Int, end: Int, width: Int, polynomial: Int): Int {
        var value = 0; val high = 1 shl (width - 1); val mask = (1 shl width) - 1
        for (i in start until end) {
            value = value xor (u(i) shl (width - 8))
            repeat(8) {value = ((value shl 1) xor if (value and high != 0) polynomial else 0) and mask}
        }
        return value
    }
    private fun u(at: Int) = pending[at].toInt() and 255
    private fun word(at: Int) = (u(at) shl 8) or u(at+1)
    companion object { const val LIMIT = 128 * 1024 }
}
