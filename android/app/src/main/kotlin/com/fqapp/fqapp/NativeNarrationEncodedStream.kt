package com.fqapp.fqapp

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Recognizes complete transport frames from bytes, independently of HTTP hints. */
internal class NativeNarrationEncodedProbe {
    private var pending = ByteArray(8192)
    private var pendingSize = 0
    private var selected: String? = null
    private var first = true
    private var frames = 0L
    private var samples = 0L
    private var rate = 0
    private var serial: Int? = null
    private var sequence = 0
    private var packets = 0
    private var preSkip = 0
    private var granule = 0L
    private var eos = false
    private var wav: NativeNarrationWavProbe? = null
    private var flac: NativeNarrationFlacProbe? = null
    private val packet = ByteArrayOutputStream()
    val mimeType: String? get() = selected
    val ready: Boolean get() = flac?.ready ?: wav?.ready ?: if (selected == "audio/ogg") packets >= 3 else frames >= 2
    val durationMs: Long get() = flac?.durationMs ?: wav?.durationMs ?: if (selected == "audio/ogg")
        ((granule - preSkip).coerceAtLeast(0) * 1000 / 48_000)
        else if (rate > 0) samples * 1000 / rate else 0

    fun offer(bytes: ByteArray) {
        wav?.let { it.offer(bytes); return }
        flac?.let { it.offer(bytes); return }
        val required = pendingSize + bytes.size
        if (required > pending.size) pending = pending.copyOf(maxOf(required, pending.size * 2))
        bytes.copyInto(pending, pendingSize); pendingSize = required
        var at = 0
        while (true) {
            val left = pendingSize - at
            if (selected == null) {
                if (left < 4) break
                if (tag(at, "fLaC")) {
                    val probe = NativeNarrationFlacProbe()
                    probe.offer(pending.copyOfRange(at, pendingSize))
                    flac = probe; selected = "audio/flac"; pendingSize = 0
                    return
                }
                if (tag(at, "RIFF")) {
                    if (left < 12) break
                    val probe = NativeNarrationWavProbe()
                    probe.offer(pending.copyOfRange(at, pendingSize))
                    wav = probe; selected = "audio/wav"; pendingSize = 0
                    return
                }
                if (first && tag(at, "ID3")) {
                    if (left < 10) break
                    require((3..4).contains(u(at + 3)) && (6..9).all { u(at + it) < 128 })
                    val size = (6..9).fold(0) { size, i -> (size shl 7) or u(at + i) }
                    val total = 10 + size + if (u(at + 5) and 0x10 != 0) 10 else 0
                    require(total <= MAX_REMAINDER) { "朗读音频头超过限制" }
                    if (left < total) break
                    at += total; first = false; continue
                }
                selected = when {
                    tag(at, "OggS") -> "audio/ogg"
                    u(at) == 255 && u(at + 1) and 0xf6 == 0xf0 -> "audio/aac"
                    u(at) == 255 && u(at + 1) and 0xe0 == 0xe0 -> "audio/mpeg"
                    else -> throw IOException("增长播放不支持该音频格式，等待完整文件")
                }
            }
            val used = when (selected) {
                "audio/mpeg" -> mp3(at, left)
                "audio/aac" -> adts(at, left)
                else -> ogg(at, left)
            }
            if (used == 0) break
            at += used; first = false
        }
        if (at > 0) { pending.copyInto(pending, 0, at, pendingSize); pendingSize -= at }
        require(pendingSize <= MAX_REMAINDER) { "朗读音频帧超过限制" }
        if (pending.size > MAX_REMAINDER) pending = pending.copyOf(MAX_REMAINDER)
    }

    fun finish() {
        wav?.let { it.finish(); return }
        flac?.let { it.finish(); return }
        require(ready && pendingSize == 0 && packet.size() == 0 &&
            (selected != "audio/ogg" || eos)) { "压缩朗读音频不完整" }
    }

    private fun mp3(at: Int, left: Int): Int {
        if (left < 4) return 0
        val b1 = u(at + 1); val b2 = u(at + 2)
        val version = (b1 shr 3) and 3
        require(u(at) == 255 && b1 and 0xe0 == 0xe0 && version != 1 && (b1 shr 1) and 3 == 1)
        val index = b2 shr 4; val frequency = (b2 shr 2) and 3
        require(index in 1..14 && frequency < 3)
        val hz = intArrayOf(44_100, 48_000, 32_000)[frequency] / when (version) { 3 -> 1; 2 -> 2; else -> 4 }
        val kbps = (if (version == 3) intArrayOf(32,40,48,56,64,80,96,112,128,160,192,224,256,320)
            else intArrayOf(8,16,24,32,40,48,56,64,80,96,112,128,144,160))[index - 1]
        val length = (if (version == 3) 144_000 else 72_000) * kbps / hz + ((b2 shr 1) and 1)
        require(length >= 4 && (rate == 0 || rate == hz))
        if (left < length) return 0
        rate = hz; samples += if (version == 3) 1152 else 576; frames++
        return length
    }

    private fun adts(at: Int, left: Int): Int {
        if (left < 7) return 0
        require(u(at) == 255 && u(at + 1) and 0xf6 == 0xf0)
        val frequency = (u(at + 2) shr 2) and 15
        val channels = ((u(at + 2) and 1) shl 2) or (u(at + 3) shr 6)
        require(frequency <= 12 && channels in 1..2 && u(at + 6) and 3 == 0)
        val hz = intArrayOf(96_000,88_200,64_000,48_000,44_100,32_000,24_000,22_050,16_000,12_000,11_025,8_000,7_350)[frequency]
        val length = ((u(at + 3) and 3) shl 11) or (u(at + 4) shl 3) or (u(at + 5) shr 5)
        val header = if (u(at + 1) and 1 != 0) 7 else 9
        require(length > header && (rate == 0 || rate == hz))
        if (left < length) return 0
        rate = hz; samples += 1024; frames++
        return length
    }

    private fun ogg(at: Int, left: Int): Int {
        if (left < 27) return 0
        require(!eos && tag(at, "OggS") && u(at + 4) == 0 && u(at + 5) and 0xf8 == 0)
        val segments = u(at + 26)
        if (left < 27 + segments) return 0
        val length = 27 + segments + (0 until segments).sumOf { u(at + 27 + it) }
        if (left < length) return 0
        val values = ByteBuffer.wrap(pending, at, length).order(ByteOrder.LITTLE_ENDIAN)
        val streamId = values.getInt(at + 14); val number = values.getInt(at + 18)
        require((serial == null && number == 0 && u(at + 5) and 2 != 0) ||
            (serial == streamId && number == sequence))
        require((u(at + 5) and 1 != 0) == (packet.size() > 0))
        var crc = 0
        for (i in 0 until length) {
            crc = crc xor ((if (i in 22..25) 0 else u(at + i)) shl 24)
            repeat(8) { crc = (crc shl 1) xor if (crc < 0) 0x04c11db7 else 0 }
        }
        require(crc == values.getInt(at + 22)) { "Ogg 朗读音频校验失败" }
        serial = streamId; sequence = number + 1
        val nextGranule = values.getLong(at + 6)
        if (nextGranule >= 0) { require(nextGranule >= granule); granule = nextGranule }
        var cursor = at + 27 + segments
        repeat(segments) { i ->
            val count = u(at + 27 + i)
            require(packet.size() + count <= MAX_REMAINDER)
            packet.write(pending, cursor, count); cursor += count
            if (count < 255) {
                val bytes = packet.toByteArray(); packet.reset()
                when (packets) {
                    0 -> {
                        require(bytes.size >= 19 && bytes.copyOfRange(0, 8).contentEquals("OpusHead".toByteArray()) &&
                            bytes[8].toInt() == 1 && bytes[9].toInt() in 1..2 && bytes[18].toInt() == 0)
                        preSkip = (bytes[10].toInt() and 255) or ((bytes[11].toInt() and 255) shl 8)
                    }
                    1 -> require(bytes.size >= 16 && bytes.copyOfRange(0, 8).contentEquals("OpusTags".toByteArray()))
                    else -> require(bytes.isNotEmpty())
                }
                packets++
            }
        }
        eos = u(at + 5) and 4 != 0
        return length
    }

    private fun u(at: Int) = pending[at].toInt() and 255
    private fun tag(at: Int, value: String) = value.indices.all { u(at + it) == value[it].code }
    companion object { const val MAX_REMAINDER = 128 * 1024 }
}

/** Disk spool keeps compressed bytes intact while Media3 waits at the live end. */
internal class NativeNarrationEncodedStream(
    override val file: File,
    private val limit: Long = 20L * 1024 * 1024,
    private val firstAudio: () -> Unit = {},
) : NativeNarrationGrowingStream {
    private val lock = Object()
    private var probe = NativeNarrationEncodedProbe()
    private var storage: RandomAccessFile? = RandomAccessFile(file, "rw").also { handle ->
        try {
            handle.setLength(0)
        } catch (failure: IOException) {
            try { handle.close() } catch (closing: IOException) { failure.addSuppressed(closing) }
            throw failure
        }
    }
    private var size = 0L
    private var failure: IOException? = null
    private var finished = false
    private var disposed = false
    private var announced = false
    override val hasAudio get() = synchronized(lock) { announced }
    override val failed get() = synchronized(lock) { failure != null || disposed }
    override val byteCount get() = synchronized(lock) { size }
    override val durationMs get() = synchronized(lock) { if (finished && failure == null) probe.durationMs else 0 }
    override val mimeType get() = synchronized(lock) { probe.mimeType }

    fun resetUnpublished() = synchronized(lock) {
        if (disposed || finished || announced) return@synchronized
        try {
            storage!!.setLength(0); size = 0; failure = null
            probe = NativeNarrationEncodedProbe()
        } catch (_: Exception) { failLocked("无法重置压缩朗读输入") }
    }

    override fun offer(bytes: ByteArray) {
        var at = 0
        while (at < bytes.size) {
            val end = minOf(at + 64 * 1024, bytes.size)
            if (!offerChunk(bytes, at, end)) return
            at = end
        }
    }

    private fun offerChunk(bytes: ByteArray, start: Int, end: Int): Boolean {
        var notify = false
        synchronized(lock) {
            if (disposed || finished || failure != null) return false
            try {
                val count = end - start
                require(size + count <= limit)
                probe.offer(bytes.copyOfRange(start, end))
                storage!!.seek(size); storage!!.write(bytes, start, count); size += count
                if (!announced && probe.ready) { announced = true; notify = true }
                lock.notifyAll()
            } catch (_: Exception) {
                failLocked("压缩音频流无效或超过容量，等待完整文件")
                return false
            }
        }
        if (notify) firstAudio()
        return true
    }

    override fun finish() = synchronized(lock) {
        if (disposed || finished || failure != null) return@synchronized
        try { probe.finish(); finished = true; lock.notifyAll() }
        catch (_: Exception) { failLocked("压缩朗读音频不完整，等待完整文件") }
    }
    override fun fail(message: String) = synchronized(lock) { failLocked(message) }
    private fun failLocked(message: String) {
        if (failure == null && !disposed) failure = IOException(message)
        lock.notifyAll()
    }
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, length: Int, cancelled: () -> Boolean): Int {
        require(position >= 0 && offset >= 0 && length >= 0 && offset <= buffer.size - length)
        if (length == 0) return 0
        synchronized(lock) {
            while (true) {
                if (cancelled() || disposed) throw IOException("朗读压缩流读取已关闭")
                failure?.let { throw it }
                if (position < size) {
                    storage!!.seek(position)
                    return storage!!.read(buffer, offset, minOf(length.toLong(), size - position).toInt())
                }
                if (finished) return -1
                try { lock.wait() } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt(); throw IOException("朗读压缩流读取被中断")
                }
            }
        }
    }
    override fun wakeReaders() = synchronized(lock) { lock.notifyAll() }
    override fun close() = synchronized(lock) {
        if (disposed) return@synchronized
        disposed = true; runCatching { storage?.close() }; storage = null
        file.delete(); lock.notifyAll()
    }
}
