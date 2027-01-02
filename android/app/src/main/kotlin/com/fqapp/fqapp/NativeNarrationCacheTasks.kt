package com.fqapp.fqapp

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.io.File
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Disk scans never run on the platform channel's main thread. */
internal object NativeNarrationCacheTasks {
    private val worker = ThreadPoolExecutor(0, 1, 30, TimeUnit.SECONDS, LinkedBlockingQueue<Runnable>())
    private val main = Handler(Looper.getMainLooper())
    private val closedClients = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    fun configuredCapacity(context: Context, fallback: Long?): Long {
        val stored = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .all["flutter.read_aloud_audio_cache_gib_v1"] as? Number
        // An older Dart cache or service manifest must not undo a saved change.
        return stored?.toLong()?.takeIf { it in 1..1024 }?.let { it * 1024 * 1024 * 1024 }
            ?: fallback?.takeIf { it >= 0 } ?: (5L * 1024 * 1024 * 1024)
    }

    fun shared(context: Context, client: String, session: String, operation: Long, path: String,
        pins: List<String>, budget: Long, begin: Boolean, done: (Boolean?, String?) -> Unit) {
        val application = context.applicationContext
        worker.execute {
            try {
                check(client !in closedClients)
                require(session.matches(Regex("[a-zA-Z0-9_-]{1,100}")) && operation >= 0 && budget >= 0)
                val root = File(application.cacheDir, "native-narration/audio")
                val external = File(application.cacheDir, "fq-http-tts-cache-v1")
                // A custom/test cache is not part of these application trees.
                if (File(path).canonicalFile != external.canonicalFile) {
                    main.post { try { done(false, null) } catch (_: RuntimeException) { /* Engine detached. */ } }
                    return@execute
                }
                val configured = configuredCapacity(application, budget)
                if (begin) NativeNarrationCache.beginDart(root, external, "$client/$session", operation, pins.toSet(), configured)
                else NativeNarrationCache.endDart(root, external, "$client/$session", operation, pins.toSet(), configured)
                main.post { try { done(true, null) } catch (_: RuntimeException) { /* Engine detached. */ } }
            } catch (_: Exception) {
                main.post { try { done(null, "共享朗读缓存维护失败") } catch (_: RuntimeException) { /* Engine detached. */ } }
            }
        }
    }

    fun closeClient(context: Context, client: String) {
        closedClients.add(client)
        val root = File(context.applicationContext.cacheDir, "native-narration/audio")
        worker.execute {
            try { NativeNarrationCache.releaseDartClient(root, client) }
            catch (error: Exception) {
                Log.w("NarrationCache", "client cleanup failed (${error.javaClass.simpleName})")
            }
        }
    }

    fun run(context: Context, bookId: String?, budget: Long?, clear: Boolean,
        done: (Map<String, Any>?, String?) -> Unit) {
        val application = context.applicationContext
        worker.execute {
            try {
                val root = File(application.cacheDir, "native-narration/audio")
                val external = File(application.cacheDir, "fq-http-tts-cache-v1")
                val configured = configuredCapacity(application, budget)
                NativeNarrationCache.configureShared(root, external, configured)
                val scope = bookId?.let(NativeNarrationCache::scope)
                val result: Map<String, Any> = if (clear) {
                    require(scope != null)
                    NativeNarrationCache.clearBook(root, scope).toMap()
                } else {
                    if (budget != null) {
                        NativeNarrationCache.prune(root, configured,
                            externalRoot = external)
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
