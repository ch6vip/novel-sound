package com.fqapp.fqapp

import android.os.Handler
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

private typealias Payload = Map<String, Any?>
private typealias Reply = (Result<Payload?>) -> Unit

/**
 * Only provider I/O runs in the pool. All state changes, including timeouts,
 * run on the platform thread. Don't queue stale opens behind a stuck provider.
 */
internal class BookSourceReads(private val main: Handler) {
    private class Pending(val hash: String?, var reply: Reply?) : Runnable {
        override fun run() = finish(Result.success(null))

        fun finish(value: Result<Payload?>) {
            val callback = reply
            reply = null
            callback?.invoke(value)
        }
    }

    private val workers = ThreadPoolExecutor(0, 3, 30, TimeUnit.SECONDS, SynchronousQueue())
    private val pending = mutableMapOf<String, Pending>()
    // One verified snapshot at most (32 MiB), consumed once on reopening.
    private class Snapshot(val token: String, val hash: String?, val payload: Payload)
    private var late: Snapshot? = null

    fun read(token: String, hash: String?, load: () -> Payload?, reply: Reply) {
        val cached = late
        if (cached?.token == token) {
            late = null
            if (cached.hash == hash) return reply(Result.success(cached.payload))
        }
        if (token in pending) return reply(Result.success(null))
        val request = Pending(hash, reply)
        pending[token] = request
        // Allow the platform reply to arrive before Dart's five-second timeout.
        main.postDelayed(request, 4500)
        try {
            workers.execute {
                val value = runCatching(load)
                main.post {
                    if (pending[token] !== request) return@post
                    pending.remove(token)
                    main.removeCallbacks(request)
                    if (request.reply != null) {
                        request.finish(value)
                    } else {
                        value.getOrNull()?.let { late = Snapshot(token, request.hash, it) }
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            forget(token)
        }
    }

    fun forget(token: String) {
        if (late?.token == token) late = null
        pending.remove(token)?.let {
            main.removeCallbacks(it)
            it.finish(Result.success(null))
        }
    }

    fun close() {
        pending.values.forEach { main.removeCallbacks(it) }
        pending.clear()
        late = null
        workers.shutdownNow()
    }
}
