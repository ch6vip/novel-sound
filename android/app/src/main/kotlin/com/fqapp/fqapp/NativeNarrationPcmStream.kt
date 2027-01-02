package com.fqapp.fqapp

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile

/** A bounded WAV spool. Readers block at the current end until more PCM arrives.
 * A reader can close and reopen at any byte offset without stopping synthesis,
 * which is required by Media3 probing, seeking and the queue's page pauses. */
internal class NativeNarrationPcmStream(
    override val file: File,
    private val limit: Long = 20L * 1024 * 1024,
    private val firstAudio: () -> Unit = {},
) : NativeNarrationGrowingStream {
    private val lock = Object()
    private var storage: RandomAccessFile? = null
    private var sampleRate = 0
    private var channels = 0
    private var audioBytes = 0L
    private var failure: IOException? = null
    private var finished = false
    private var disposed = false
    private var announced = false

    override val hasAudio: Boolean get() = synchronized(lock) { announced }
    override val failed: Boolean get() = synchronized(lock) { failure != null || disposed }
    override val byteCount: Long get() = synchronized(lock) { if (storage == null) 0 else 44 + audioBytes }
    override val mimeType: String get() = "audio/wav"
    // A provisional RIFF length is only for the decoder. Never use it to map
    // text progress, page edges or the persisted position to a fictitious time.
    override val durationMs: Long get() = synchronized(lock) {
        if (!finished || failure != null || sampleRate == 0 || channels == 0) 0
        else audioBytes * 1000 / (sampleRate * channels * 2)
    }

    fun begin(rate: Int, encoding: Int, channelCount: Int) = synchronized(lock) {
        if (disposed || finished || failure != null) return@synchronized
        // Android ENCODING_PCM_16BIT is 2. Other encodings use the ordinary
        // synthesizeToFile result rather than feeding an unsupported stream.
        if (rate !in 8_000..192_000 || channelCount !in 1..2 || encoding != 2) {
            failLocked(IOException("系统语音流格式不支持，等待文件音频"))
            return@synchronized
        }
        if (storage != null) {
            if (rate != sampleRate || channelCount != channels) failLocked(IOException("系统语音流格式发生变化"))
            return@synchronized
        }
        try {
            sampleRate = rate
            channels = channelCount
            storage = RandomAccessFile(file, "rw").also {
                it.setLength(0)
                it.write(header(rate, channelCount, 0x7ffffff0L))
            }
        } catch (_: Exception) {
            failLocked(IOException("无法创建系统语音流"))
        }
    }

    override fun offer(bytes: ByteArray) {
        var notify = false
        synchronized(lock) {
            if (disposed || finished || failure != null || bytes.isEmpty()) return
            val out = storage ?: return
            if (audioBytes + bytes.size + 44 > limit) {
                failLocked(IOException("系统语音流超过容量限制"))
                return
            }
            try {
                out.seek(44 + audioBytes)
                out.write(bytes)
                audioBytes += bytes.size
                if (!announced && audioBytes >= channels * 2) { announced = true; notify = true }
                lock.notifyAll()
            } catch (_: IOException) {
                failLocked(IOException("系统语音流写入失败"))
            }
        }
        if (notify) firstAudio()
    }

    override fun finish() = synchronized(lock) {
        if (disposed || finished || failure != null) return@synchronized
        if (!announced || audioBytes % (channels * 2) != 0L) {
            failLocked(IOException("系统语音流不完整"))
            return@synchronized
        }
        try {
            storage!!.seek(0)
            storage!!.write(header(sampleRate, channels, audioBytes))
            finished = true
            lock.notifyAll()
        } catch (_: IOException) {
            failLocked(IOException("系统语音流结束失败"))
        }
    }

    override fun fail(message: String) = synchronized(lock) { failLocked(IOException(message)) }
    private fun failLocked(error: IOException) {
        if (failure == null && !disposed) failure = error
        lock.notifyAll()
    }

    override fun readAt(position: Long, buffer: ByteArray, offset: Int, length: Int, cancelled: () -> Boolean): Int {
        require(position >= 0 && offset >= 0 && length >= 0 && offset <= buffer.size - length)
        if (length == 0) return 0
        synchronized(lock) {
            while (true) {
                if (cancelled()) throw IOException("系统语音流读取已关闭")
                if (disposed) throw IOException("系统语音流已释放")
                failure?.let { throw it }
                val available = if (storage == null) 0L else 44 + audioBytes
                if (position < available) {
                    val count = minOf(length.toLong(), available - position).toInt()
                    storage!!.seek(position)
                    return storage!!.read(buffer, offset, count)
                }
                if (finished) return -1
                try { lock.wait() } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    throw IOException("系统语音流读取被中断")
                }
            }
        }
    }

    override fun wakeReaders() = synchronized(lock) { lock.notifyAll() }

    override fun close() = synchronized(lock) {
        if (disposed) return@synchronized
        disposed = true
        runCatching { storage?.close() }
        storage = null
        file.delete()
        lock.notifyAll()
    }

    companion object {
        private fun header(rate: Int, channels: Int, size: Long): ByteArray {
            val out = java.nio.ByteBuffer.allocate(44).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            out.put("RIFF".toByteArray(Charsets.US_ASCII)).putInt((size + 36).toInt())
                .put("WAVEfmt ".toByteArray(Charsets.US_ASCII)).putInt(16)
                .putShort(1).putShort(channels.toShort()).putInt(rate).putInt(rate * channels * 2)
                .putShort((channels * 2).toShort()).putShort(16)
                .put("data".toByteArray(Charsets.US_ASCII)).putInt(size.toInt())
            return out.array()
        }
    }
}
