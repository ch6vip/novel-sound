package com.fqapp.fqapp

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CancellationException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicInteger

/** The immutable plan is never a grant. Compare against current local settings
 * on the worker thread, including an edited URL, options or replaced script. */
internal object NativeNarrationScriptGrant {
    const val RULES = "flutter.legado_http_tts_rules_v1"
    const val SELECTED = "flutter.legado_http_tts_selected_v1"

    fun check(manifest: JSONObject, id: String, stored: String?, selected: String?): JSONObject {
        if (!manifest.isNull("httpRuleId")) require(manifest.getString("httpRuleId") == selected)
        val expected = manifest.getJSONObject("httpSources").getJSONObject(id)
        require(expected.getString("id") == id && expected.getString("script").isNotBlank())
        val rules = JSONArray(requireNotNull(stored))
        val active = (0 until rules.length()).mapNotNull { rules.optJSONObject(it) }
            .single { it.optString("id") == id }
        require(active.remove("_localScriptConsent") == true)
        require(active.toString() == expected.toString())
        return expected
    }

    fun permitsHttp(manifest: JSONObject, id: String, stored: String?, selected: String?,
                    current: Boolean, closed: Boolean, cancelled: Boolean): Boolean {
        if (!current || closed || cancelled) return false
        return runCatching { check(manifest, id, stored, selected) }.isSuccess
    }
}

/** One lazily started, plugin-free Dart executor per service, independent of
 * PlaybackRuntimeHost. Only script cache misses need it. JS runs in disposable
 * isolates, with no Java object bridge. Intermediate script HTTP uses Dart's
 * pinned same-origin transport and requires a current local grant per send. */
internal class NativeNarrationScripts(
    private val context: Context,
    private val handler: Handler,
    private val manifest: JSONObject?,
    private val manifestProvider: (() -> JSONObject)? = null,
) {
    private val serial = AtomicInteger()
    private class Job(val args: Map<String, Any>, val sourceId: String, val cancelled: () -> Boolean) {
        val result = CompletableFuture<String>()
        @Volatile var sent = false
    }
    private val pending = mutableMapOf<Int, Job>()
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private var ready = false
    @Volatile private var closed = false
    private val idle = Runnable { if (pending.isEmpty()) releaseEngine() }

    fun resolve(recipe: JSONObject, cancelled: () -> Boolean): JSONObject {
        if (!recipe.has("scriptSource")) return recipe
        check(Looper.myLooper() != handler.looper)
        val plan = manifestProvider?.invoke() ?: requireNotNull(manifest)
        val id = recipe.getString("scriptSource")
        val preferences = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        fun approved() = NativeNarrationScriptGrant.check(plan, id,
            preferences.getString(NativeNarrationScriptGrant.RULES, null),
            preferences.getString(NativeNarrationScriptGrant.SELECTED, null))
        if (closed || cancelled()) throw CancellationException()
        val key = serial.incrementAndGet()
        val source = approved()
        val job = Job(mapOf("id" to key, "source" to source.toString(),
            "settings" to plan.getJSONObject("scriptSettings").getJSONObject(id).toString(),
            "clip" to recipe.toString()), id, cancelled)
        check(handler.post { enqueue(key, job) })
        // Cold Dart startup (including APK extraction) is not JS execution.
        // Bound both phases independently. Each JS isolate also has its own
        // stricter execution limit in LegadoTtsScript.
        var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(24)
        var dispatched = false
        try {
            while (!closed && !cancelled()) {
                val json = try { job.result.get(50, TimeUnit.MILLISECONDS) }
                catch (waiting: TimeoutException) {
                    if (!dispatched && job.sent) {
                        dispatched = true
                        // A cold dynamic catalog needs options(), voices() and
                        // synthesize(). Each isolate has 5s startup, 2s CPU and
                        // at most one bounded network budget across all helpers.
                        val timeout = source.optInt("timeoutMs", 15000).coerceIn(1000, 60000)
                        deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(3L * (timeout + 7000) + 5000)
                    }
                    if (System.nanoTime() >= deadline) {
                        throw TimeoutException(if (dispatched) "朗读脚本处理超时" else "朗读脚本引擎启动超时")
                    }
                    continue
                }
                approved()
                if (closed || cancelled()) throw CancellationException()
                return JSONObject(json)
            }
            throw CancellationException()
        } finally {
            if (job.result.cancel(false)) handler.post {
                if (pending.remove(key)?.sent == true) channel?.invokeMethod("cancel", mapOf("id" to key))
                if (!ready && pending.isEmpty()) releaseEngine() else releaseWhenIdle()
            }
        }
    }

    private fun enqueue(key: Int, job: Job) {
        if (closed || job.result.isDone) { job.result.cancel(false); return }
        pending[key] = job
        handler.removeCallbacks(idle)
        try {
            if (engine == null) {
                val created = FlutterEngine(context, null, false)
                engine = created
                channel = MethodChannel(created.dartExecutor.binaryMessenger, "fqapp/native_narration_scripts")
                channel!!.setMethodCallHandler { call, result ->
                    if (created !== engine || closed) {
                        if (call.method == "approveHttp") result.success(false) else result.notImplemented()
                    } else if (call.method == "approveHttp") {
                        val key = call.argument<Number>("id")?.toInt()
                        val active = pending[key]
                        if (key == null || active == null || !active.sent || active.result.isDone || active.cancelled()) {
                            result.success(false)
                        } else {
                            CompletableFuture.supplyAsync {
                                val preferences = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                                NativeNarrationScriptGrant.permitsHttp(manifestProvider?.invoke() ?: requireNotNull(manifest), active.sourceId,
                                    preferences.getString(NativeNarrationScriptGrant.RULES, null),
                                    preferences.getString(NativeNarrationScriptGrant.SELECTED, null),
                                    current = true, closed = closed, cancelled = active.cancelled() || active.result.isDone)
                            }.whenComplete { allowed, failure -> handler.post {
                                val current = created === engine && pending[key] === active && active.sent &&
                                    !closed && !active.cancelled() && !active.result.isDone
                                result.success(failure == null && allowed == true && current)
                            } }
                        }
                    } else if (call.method == "ready") {
                        ready = true
                        result.success(null)
                        pending.toList().forEach { (id, item) -> dispatch(id, item) }
                    } else result.notImplemented()
                }
                val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
                created.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(
                    bundle, "package:fqapp/services/legado_tts_script.dart", "nativeNarrationScriptMain"))
            } else if (ready) dispatch(key, job)
        } catch (failure: RuntimeException) {
            pending.values.forEach { it.result.completeExceptionally(failure) }
            pending.clear()
            releaseEngine()
        }
    }

    private fun dispatch(key: Int, job: Job) {
        if (job.sent || job.result.isDone || pending[key] !== job) return
        job.sent = true
        channel!!.invokeMethod("resolve", job.args, object : MethodChannel.Result {
            override fun success(result: Any?) = finish(result as? String)
            override fun error(code: String, message: String?, details: Any?) = finish(null, code)
            override fun notImplemented() = finish(null)
            private fun finish(value: String?, code: String? = null) {
                if (pending.remove(key) !== job) return
                if (value == null) job.result.completeExceptionally(when (code) {
                    "interpreter_timeout" -> TimeoutException("朗读脚本解释器启动超时")
                    "execution_timeout" -> TimeoutException("朗读脚本执行超时")
                    else -> IllegalStateException("朗读脚本执行失败")
                })
                else job.result.complete(value)
                releaseWhenIdle()
            }
        })
    }

    private fun releaseWhenIdle() {
        if (!closed && pending.isEmpty()) handler.postDelayed(idle, 30_000)
    }

    private fun releaseEngine() {
        handler.removeCallbacks(idle)
        if (engine == null) return
        channel?.setMethodCallHandler(null)
        channel = null
        ready = false
        engine?.destroy()
        engine = null
    }

    fun close() {
        if (closed) return
        closed = true
        pending.values.forEach { it.result.cancel(false) }
        pending.clear()
        handler.removeCallbacks(idle)
        if (!ready) { releaseEngine(); return }
        // Never block Android's main thread. Let Dart cancel its child isolates
        // before destroying the root, even if a worker just cancelled its job.
        handler.postDelayed(idle, 5_000)
        channel?.invokeMethod("shutdown", null, object : MethodChannel.Result {
            override fun success(result: Any?) = releaseEngine()
            override fun error(code: String, message: String?, details: Any?) = Unit
            override fun notImplemented() = Unit
        })
    }
}
