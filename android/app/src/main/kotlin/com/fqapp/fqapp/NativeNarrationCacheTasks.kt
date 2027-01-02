package com.fqapp.fqapp

import android.content.Context
import android.os.Handler
import android.os.Looper
import java.io.File
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Disk scans never run on the platform channel's main thread. */
internal object NativeNarrationCacheTasks {
    private val worker = ThreadPoolExecutor(0, 1, 30, TimeUnit.SECONDS, LinkedBlockingQueue<Runnable>())
    private val main = Handler(Looper.getMainLooper())

    fun run(context: Context, bookId: String?, budget: Long?, clear: Boolean,
        done: (Map<String, Any>?, String?) -> Unit) {
        val application = context.applicationContext
        worker.execute {
            try {
                val root = File(application.cacheDir, "native-narration/audio")
                val scope = bookId?.let(NativeNarrationCache::scope)
                val result: Map<String, Any> = if (clear) {
                    require(scope != null)
                    NativeNarrationCache.clearBook(root, scope).toMap()
                } else {
                    if (budget != null) {
                        NativeNarrationCache.prune(root, budget,
                            externalRoot = File(application.cacheDir, "fq-http-tts-cache-v1"))
                    }
                    NativeNarrationCache.usage(root, scope).toMap()
                }
                main.post { try { done(result, null) } catch (_: RuntimeException) { /* UI detached. */ } }
            } catch (_: Exception) {
                main.post { try { done(null, "后台朗读缓存操作失败") } catch (_: RuntimeException) { /* UI detached. */ } }
            }
        }
    }
}
