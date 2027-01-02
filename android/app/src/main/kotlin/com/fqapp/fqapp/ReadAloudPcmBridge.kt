package com.fqapp.fqapp

import io.flutter.plugin.common.BinaryMessenger
import java.io.File
import java.util.IdentityHashMap
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ExecutorService
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** A messenger can consume only the system streams opened by its own player plugin. */
internal object ReadAloudPcmStreams {
    private val bridges = IdentityHashMap<BinaryMessenger, ReadAloudPcmBridge>()

    @Synchronized fun register(messenger: BinaryMessenger, bridge: ReadAloudPcmBridge) {
        bridges[messenger] = bridge
    }

    @Synchronized fun unregister(messenger: BinaryMessenger, bridge: ReadAloudPcmBridge) {
        if (bridges[messenger] === bridge) bridges.remove(messenger)
    }

    @Synchronized fun systemAudio(messenger: BinaryMessenger, path: String,
        onFirst: () -> Unit): TtsFileSynthesizer.Audio? = bridges[messenger]?.systemAudio(path, onFirst)
}

/** Foreground PCM uses the existing native spool and cache accounting.
 * File creation, appends, header completion and deletion share one bounded worker.
 * Paths are capabilities from this instance's registry, never arbitrary files. */
internal class ReadAloudPcmBridge(
    private val root: File,
    private val dispatch: (() -> Unit) -> Unit = { it() },
    private val worker: ExecutorService = ThreadPoolExecutor(1, 1, 0, TimeUnit.MILLISECONDS,
        ArrayBlockingQueue(64), { task -> Thread(task, "read-aloud-pcm").apply { isDaemon = true } },
        ThreadPoolExecutor.AbortPolicy()),
) : AutoCloseable {
    private class Session(val pcm: NativeNarrationGrowingStream, val system: Boolean) {
        var accepting = true
        var released = false
        var claimed = false
        var onFirst: (() -> Unit)? = null
        val releaseCallbacks = mutableListOf<(Boolean) -> Unit>()
    }

    private val lock = Any()
    private val streams = mutableMapOf<String, Session>()
    private val retired = mutableListOf<Session>()
    private var closed = false
    private var pendingBytes = 0L

    fun open(bookId: String, sampleRate: Int?, channels: Int?, system: Boolean = false,
        result: (String?) -> Unit) = openInput(bookId, sampleRate, channels, system, false, result)

    fun openEncoded(bookId: String, result: (String?) -> Unit) =
        openInput(bookId, null, null, false, true, result)

    private fun openInput(bookId: String, sampleRate: Int?, channels: Int?, system: Boolean,
        encoded: Boolean, result: (String?) -> Unit) {
        if (bookId.isEmpty() || !system && !encoded &&
            (sampleRate == null || channels == null || sampleRate !in 8_000..192_000 || channels !in 1..2)) {
            dispatch { result(null) }; return
        }
        val accepted = synchronized(lock) {
            if (closed) false else enqueue(0) {
                var file: File? = null
                var pcm: NativeNarrationGrowingStream? = null
                try {
                    val allowed = synchronized(lock) { !closed && streams.size < MAX_STREAMS }
                    if (!allowed) { dispatch { result(null) }; return@enqueue }
                    val target = NativeNarrationCache.createStream(root, NativeNarrationCache.scope(bookId))
                    file = target
                    lateinit var session: Session
                    val first: () -> Unit = {
                        dispatch {
                            val callback = synchronized(lock) {
                                if (closed || session.released || session.pcm.failed) null
                                else session.onFirst.also { session.onFirst = null }
                            }
                            callback?.invoke()
                        }
                    }
                    val value: NativeNarrationGrowingStream = if (encoded)
                        NativeNarrationEncodedStream(target, firstAudio = first)
                        else NativeNarrationPcmStream(target, firstAudio = first)
                    pcm = value
                    session = Session(value, system)
                    if (!system && !encoded) (value as NativeNarrationPcmStream).begin(sampleRate!!, 2, channels!!)
                    val path = target.absolutePath
                    val installed = synchronized(lock) {
                        if (closed || value.failed) false else { streams[path] = session; true }
                    }
                    if (!installed) {
                        closeStream(value)
                        dispatch { result(null) }
                    } else dispatch {
                        // Detachment between disk creation and its reply must
                        // not hand a caller a stream whose owner has retired.
                        result(if (synchronized(lock) { streams[path] === session && !closed }) path else null)
                    }
                } catch (_: Exception) {
                    if (pcm != null) closeStream(pcm)
                    else file?.let { it.delete(); NativeNarrationCache.releaseStream(it) }
                    dispatch { result(null) }
                }
            }
        }
        if (!accepted) dispatch { result(null) }
    }

    fun append(path: String, bytes: ByteArray, result: (Boolean) -> Unit) =
        append(path, bytes, false, false, result)

    fun appendEncoded(path: String, bytes: ByteArray, result: (Boolean, Boolean, String?) -> Unit) =
        append(path, bytes, false, true) { accepted ->
            val stream = stream(path)
            result(accepted, accepted && stream?.hasAudio == true, stream?.mimeType)
        }

    private fun append(path: String, bytes: ByteArray, system: Boolean, encoded: Boolean, result: (Boolean) -> Unit) {
        var rejectedStream: NativeNarrationGrowingStream? = null
        val accepted = synchronized(lock) {
            val current = streams[path]
            if (closed || current == null || current.released || !current.accepting || current.system != system ||
                (current.pcm is NativeNarrationEncodedStream) != encoded) false
            else if (bytes.size > MAX_CHUNK_BYTES || pendingBytes + bytes.size > MAX_PENDING_BYTES) {
                rejectedStream = current.pcm
                false
            }
            else {
                val owned = bytes.copyOf()
                enqueue(owned.size) {
                    val alive = synchronized(lock) { !closed && !current.released }
                    if (alive) current.pcm.offer(owned)
                    dispatch { result(alive && !current.pcm.failed) }
                }.also { if (!it) rejectedStream = current.pcm }
            }
        }
        if (!accepted) {
            // A dropped frame must never turn into apparently complete audio.
            rejectedStream?.fail("朗读 PCM 写入已停止或超过容量限制")
            dispatch { result(false) }
        }
    }

    fun end(path: String, success: Boolean, result: (Boolean) -> Unit) {
        var rejectedStream: NativeNarrationGrowingStream? = null
        val accepted = synchronized(lock) {
            val current = streams[path]
            if (closed || current == null || current.released || !current.accepting) false
            else {
                current.accepting = false
                enqueue(0) {
                    val alive = synchronized(lock) { !closed && !current.released }
                    if (alive) {
                        if (success) current.pcm.finish() else current.pcm.fail("朗读 PCM 生成失败")
                    }
                    dispatch { result(alive && !current.pcm.failed) }
                }.also { if (!it) rejectedStream = current.pcm }
            }
        }
        if (!accepted) {
            rejectedStream?.fail("朗读 PCM 已停止")
            dispatch { result(false) }
        }
    }

    fun release(path: String, result: (Boolean) -> Unit = {}) {
        val session = synchronized(lock) {
            streams.remove(path)?.also {
                it.accepting = false; it.released = true
                it.releaseCallbacks.add(result)
                retired.add(it)
            }
        }
        if (session == null) { dispatch { result(true) }; return }
        session.pcm.fail("朗读 PCM 已释放")
        synchronized(lock) { enqueue(0) {} }
        // If the queue is full, a previously accepted operation drains retired
        // streams in its finally block. Release acknowledgements follow close.
    }

    fun stream(path: String): NativeNarrationGrowingStream? = synchronized(lock) {
        streams[path]?.takeIf { !closed && !it.released }?.pcm
    }

    fun systemAudio(path: String, onFirst: () -> Unit): TtsFileSynthesizer.Audio? = synchronized(lock) {
        val session = streams[path]?.takeIf { !closed && it.system && !it.released && it.accepting && !it.claimed }
            ?: return@synchronized null
        session.claimed = true
        session.onFirst = onFirst
        object : TtsFileSynthesizer.Audio {
            override fun begin(sampleRate: Int, encoding: Int, channels: Int) {
                val accepted = synchronized(lock) {
                    if (closed || session.released || !session.accepting) false
                    else enqueue(0) {
                        if (synchronized(lock) { !closed && !session.released }) {
                            (session.pcm as NativeNarrationPcmStream).begin(sampleRate, encoding, channels)
                        }
                    }
                }
                if (!accepted && synchronized(lock) { !closed && !session.released && session.accepting }) {
                    session.pcm.fail("朗读 PCM 初始化已停止")
                }
            }
            override fun available(bytes: ByteArray) = append(path, bytes, true, false) {}
        }
    }

    /** Called while holding lock. The worker always settles byte reservations. */
    private fun enqueue(bytes: Int, action: () -> Unit): Boolean {
        if (pendingBytes + bytes > MAX_PENDING_BYTES) return false
        pendingBytes += bytes
        return try {
            worker.execute {
                try { action() } finally {
                    synchronized(lock) { pendingBytes -= bytes }
                    drainReleased()
                }
            }
            true
        } catch (_: RejectedExecutionException) {
            pendingBytes -= bytes
            false
        }
    }

    private fun drainReleased() {
        val removed = synchronized(lock) { retired.toList().also { retired.clear() } }
        for (session in removed) {
            val success = try { closeStream(session.pcm); true } catch (_: Exception) { false }
            session.releaseCallbacks.forEach { callback -> dispatch { callback(success) } }
        }
    }

    private fun closeStream(pcm: NativeNarrationGrowingStream) {
        try { pcm.close() } finally { NativeNarrationCache.releaseStream(pcm.file) }
    }

    override fun close() {
        val removed = synchronized(lock) {
            if (closed) return
            closed = true
            streams.values.toList().also { values ->
                values.forEach { it.accepting = false; it.released = true }
                retired.addAll(values)
                streams.clear()
            }
        }
        removed.forEach { it.pcm.fail("朗读 PCM 所属播放器已关闭") }
        synchronized(lock) { enqueue(0) {} }
        worker.shutdown()
    }

    companion object {
        private const val MAX_STREAMS = 32
        private const val MAX_CHUNK_BYTES = 1024 * 1024
        private const val MAX_PENDING_BYTES = 4L * 1024 * 1024
    }
}
