package com.fqapp.fqapp.readaloud

import android.content.Context
import android.os.Handler
import android.os.Looper
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Measurements operate on app-owned narration cache files, never URLs. */
internal class ReadAloudLoudnessTasks(context: Context) {
    private val roots = listOf(context.cacheDir, context.filesDir, context.noBackupFilesDir)
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { task -> Thread(task, "read-aloud-loudness") }
    private val requests = ConcurrentHashMap<String, Request>()
    @Volatile private var closed = false

    private class Request(val completion: (TtsAudioAnalysis?) -> Unit) {
        val cancelled = AtomicBoolean()
        val completed = AtomicBoolean()
    }

    fun measure(id: String, path: String, completion: (Double?) -> Unit) {
        analyze(id, path) { completion(it?.lufs) }
    }

    fun analyze(id: String, path: String, completion: (TtsAudioAnalysis?) -> Unit) {
        if (closed || id.length !in 1..160 || path.length !in 1..4096 || requests.size >= 8) {
            completion(null)
            return
        }
        val request = Request(completion)
        if (requests.putIfAbsent(id, request) != null) {
            completion(null)
            return
        }
        try {
            worker.execute {
                val result = runCatching {
                    val file = File(path).canonicalFile
                    require(file.isFile && roots.any { file.toPath().startsWith(it.canonicalFile.toPath()) })
                    TtsLoudnessAnalyzer.analyze(file) { closed || request.cancelled.get() || Thread.currentThread().isInterrupted }
                }.getOrNull()
                main.post {
                    requests.remove(id, request)
                    finish(request, if (closed || request.cancelled.get()) null else result)
                }
            }
        } catch (_: RuntimeException) {
            requests.remove(id, request)
            finish(request, null)
        }
    }

    fun cancel(id: String) {
        val request = requests[id] ?: return
        request.cancelled.set(true)
        // Keep the queue entry until its worker drains it. Repeated cancellation
        // therefore cannot bypass the eight-request bound.
        finish(request, null)
    }

    private fun finish(request: Request, result: TtsAudioAnalysis?) {
        if (request.completed.compareAndSet(false, true)) request.completion(result)
    }

    fun close() {
        closed = true
        requests.values.forEach { request -> request.cancelled.set(true); finish(request, null) }
        requests.clear()
        worker.shutdownNow()
    }
}
