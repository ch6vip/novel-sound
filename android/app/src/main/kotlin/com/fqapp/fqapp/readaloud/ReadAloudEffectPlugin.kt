package com.fqapp.fqapp.readaloud

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.app.ActivityManager
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.SharedMemory
import android.os.SystemClock
import android.view.SurfaceControlViewHost
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/** Imported code never enters this process. The only renderer IPC capabilities
 * are a sealed archive, bounded text parameters and one child surface. */
class ReadAloudEffectPlugin : FlutterPlugin {
    private var factory: EffectViewFactory? = null
    private var capabilities: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val created = EffectViewFactory(binding.applicationContext, binding.binaryMessenger)
        check(binding.platformViewRegistry.registerViewFactory(VIEW_TYPE, created))
        factory = created
        capabilities = MethodChannel(binding.binaryMessenger, VIEW_TYPE).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "available" -> result.success(available(binding.applicationContext))
                    "setApproved" -> {
                        val arguments = call.arguments as? Map<*, *>
                        val path = arguments?.get("archivePath") as? String
                        val digest = arguments?.get("sha256") as? String
                        val approved = arguments?.get("approved") as? Boolean
                        if (path == null || digest == null || approved == null) result.success(false)
                        else created.setApproved(path, digest, approved) { result.success(it) }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        capabilities?.setMethodCallHandler(null)
        capabilities = null
        factory?.release()
        factory = null
    }

    companion object {
        const val VIEW_TYPE = "fqapp/read_aloud_effect"

        @Suppress("DEPRECATION")
        internal fun available(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < 30) return false
            return try {
                val info = context.packageManager.getServiceInfo(ComponentName(context, ReadAloudEffectService::class.java), 0)
                info.enabled && !info.exported && info.flags and ServiceInfo.FLAG_ISOLATED_PROCESS != 0 &&
                    info.applicationInfo.uid == android.os.Process.myUid()
            } catch (_: Exception) { false }
        }
    }
}

private data class EffectRequest(
    val archivePath: String,
    val sha256: String,
    val entryClass: String,
    val values: Map<String, String>,
) {
    fun sameCode(other: EffectRequest) = archivePath == other.archivePath && sha256 == other.sha256 && entryClass == other.entryClass

    companion object {
        fun read(raw: Any?): EffectRequest {
            require(raw is Map<*, *>)
            val path = requireNotNull(raw["archivePath"] as? String)
            val digest = requireNotNull(raw["sha256"] as? String)
            val entry = requireNotNull(raw["entryClass"] as? String)
            require(path.length <= 4096)
            ReadAloudEffectSecurity.requireDigest(digest)
            ReadAloudEffectSecurity.requireEntryClass(entry)
            return EffectRequest(path, digest, entry, ReadAloudEffectSecurity.values(raw["values"]))
        }
    }
}

private class EffectViewFactory(
    private val context: Context,
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newFixedThreadPool(2)
    private val approvals = ReadAloudEffectApprovals(context)
    private val views = mutableSetOf<EffectPlatformView>()
    private var disposed = false

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val view = EffectPlatformView(context, messenger, viewId, approvals, { task -> worker.execute(task) }) { views.remove(it) }
        views.add(view)
        // Dart installs its per-view callback before sending the first full
        // update. Starting here could lose an early ready/error callback.
        return view
    }

    fun setApproved(path: String, digest: String, approved: Boolean, finished: (Boolean) -> Unit) {
        if (disposed || approved && !ReadAloudEffectPlugin.available(context)) {
            finished(false)
            return
        }
        worker.execute {
            val result = try { approvals.setApproved(path, digest, approved) } catch (_: Exception) { false }
            main.post {
                if (!approved) views.toList().forEach { it.revoke(digest) }
                finished(result)
            }
        }
    }

    fun release() {
        disposed = true
        views.toList().forEach { it.dispose() }
        views.clear()
        worker.shutdownNow()
    }
}

private class EffectPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    private val approvals: ReadAloudEffectApprovals,
    private val work: (Runnable) -> Unit,
    private val removed: (EffectPlatformView) -> Unit,
) : PlatformView {
    private val context = context.applicationContext
    private val frame = FrameLayout(context).apply {
        setBackgroundColor(Color.TRANSPARENT)
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }
    private val channel = MethodChannel(messenger, "${ReadAloudEffectPlugin.VIEW_TYPE}/$viewId")
    private val main = Handler(Looper.getMainLooper())
    private var request: EffectRequest? = null
    private var generation = 0
    private var disposed = false
    private var failed = false
    private var surface: SurfaceView? = null
    private var memory: SharedMemory? = null
    private var connection: ServiceConnection? = null
    private var remote: Messenger? = null
    private var bound = false
    private var initialized = false
    private var ready = false
    private var startedAt = 0L
    private var lastAlive = 0L

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "update") {
                update(call.arguments)
                result.success(null)
            } else result.notImplemented()
        }
    }

    fun update(raw: Any?) {
        if (disposed) return
        val next = try { EffectRequest.read(raw) } catch (_: Exception) {
            failure(generation, "invalid_package")
            return
        }
        val previous = request
        request = next
        if (previous != null && previous.sameCode(next)) {
            if (initialized && !failed) sendValues()
            return
        }
        clear()
        failed = false
        val token = generation
        if (!ReadAloudEffectPlugin.available(context)) {
            failure(token, "unsupported_device")
            return
        }
        val child = SurfaceView(frame.context).apply {
            setBackgroundColor(Color.TRANSPARENT)
            isClickable = false
            isFocusable = false
            holder.addCallback(object : SurfaceHolder.Callback {
                override fun surfaceCreated(holder: SurfaceHolder) { if (generation == token) maybeBind(token) }
                override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
                    if (generation != token) return
                    if (initialized) send(ReadAloudEffectProtocol.RESIZE, dimensions()) else maybeBind(token)
                }
                override fun surfaceDestroyed(holder: SurfaceHolder) {
                    if (generation == token && !disposed) failure(token, "surface_lost")
                }
            })
        }
        surface = child
        frame.addView(child, FrameLayout.LayoutParams(-1, -1))
        work(Runnable {
            try {
                val sealed = approvals.snapshot(next.archivePath, next.sha256)
                val accepted = main.post {
                    if (disposed || failed || generation != token) sealed.close()
                    else {
                        memory = sealed
                        maybeBind(token)
                    }
                }
                if (!accepted) sealed.close()
            } catch (_: Throwable) {
                main.post { failure(token, "unapproved_or_changed_package") }
            }
        })
    }

    private fun dimensions() = Bundle().apply {
        putInt("width", frame.width.coerceIn(1, 8192))
        putInt("height", frame.height.coerceIn(1, 8192))
    }

    @Suppress("DEPRECATION")
    private fun maybeBind(token: Int) {
        val child = surface ?: return
        if (disposed || failed || token != generation || memory == null || bound ||
            !child.holder.surface.isValid || child.hostToken == null || frame.width <= 0 || frame.height <= 0) return
        val receiver = Messenger(Handler(Looper.getMainLooper()) { message ->
            if (disposed || failed || generation != token) {
                if (message.what == ReadAloudEffectProtocol.READY) {
                    runCatching { message.data.getParcelable<SurfaceControlViewHost.SurfacePackage>("surface")?.release() }
                }
                true
            } else {
                try {
                    when (message.what) {
                        ReadAloudEffectProtocol.ALIVE -> lastAlive = SystemClock.elapsedRealtime()
                        ReadAloudEffectProtocol.READY -> {
                            message.data.classLoader = SurfaceControlViewHost.SurfacePackage::class.java.classLoader
                            val childSurface = requireNotNull(message.data.getParcelable<SurfaceControlViewHost.SurfacePackage>("surface"))
                            if (surface === child && child.holder.surface.isValid) {
                                child.setChildSurfacePackage(childSurface)
                                ready = true
                                lastAlive = SystemClock.elapsedRealtime()
                                channel.invokeMethod("ready", null)
                            } else {
                                childSurface.release()
                                failure(token, "surface_lost")
                            }
                        }
                        else -> failure(token, "renderer_failed")
                    }
                } catch (_: Throwable) {
                    failure(token, "renderer_failed")
                }
                true
            }
        })
        val connected = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                if (disposed || failed || generation != token) return
                remote = Messenger(binder)
                val snapshot = memory ?: return failure(token, "renderer_failed")
                val parameters = request ?: return failure(token, "renderer_failed")
                val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                val data = dimensions().apply {
                    putParcelable("archive", snapshot)
                    putString("sha256", parameters.sha256)
                    putString("entryClass", parameters.entryClass)
                    putBundle("values", ReadAloudEffectProtocol.values(parameters.values))
                    putBinder("hostToken", child.hostToken)
                    putInt("displayId", child.display?.displayId ?: 0)
                    putInt("glesVersion", manager?.deviceConfigurationInfo?.reqGlEsVersion ?: 0)
                    putBoolean("lowRam", manager?.isLowRamDevice ?: true)
                }
                try {
                    remote!!.send(Message.obtain(null, ReadAloudEffectProtocol.CREATE).apply { this.data = data; replyTo = receiver })
                    initialized = true
                } catch (_: Exception) {
                    failure(token, "renderer_failed")
                } finally {
                    snapshot.close()
                    if (memory === snapshot) memory = null
                }
            }
            override fun onServiceDisconnected(name: ComponentName) { failure(token, "renderer_disconnected") }
            override fun onBindingDied(name: ComponentName) { failure(token, "renderer_disconnected") }
            override fun onNullBinding(name: ComponentName) { failure(token, "renderer_failed") }
        }
        connection = connected
        bound = true
        startedAt = SystemClock.elapsedRealtime()
        lastAlive = startedAt
        try {
            val instance = "effect_${sequence.incrementAndGet()}"
            val executor = java.util.concurrent.Executor { task -> main.post(task) }
            require(context.bindIsolatedService(Intent(context, ReadAloudEffectService::class.java), Context.BIND_AUTO_CREATE, instance, executor, connected))
            watch(token)
        } catch (_: Exception) {
            failure(token, "isolated_service_unavailable")
        }
    }

    private fun sendValues() {
        request?.let { parameters ->
            send(ReadAloudEffectProtocol.UPDATE, Bundle().apply { putBundle("values", ReadAloudEffectProtocol.values(parameters.values)) })
        }
    }

    private fun send(what: Int, data: Bundle) {
        try { remote?.send(Message.obtain(null, what).apply { this.data = data }) }
        catch (_: Exception) { failure(generation, "renderer_disconnected") }
    }

    private fun watch(token: Int) {
        main.postDelayed({
            if (!disposed && !failed && generation == token) {
                val now = SystemClock.elapsedRealtime()
                if (!ready && now - startedAt > ReadAloudEffectProtocol.TIMEOUT_MS ||
                    now - lastAlive > ReadAloudEffectProtocol.TIMEOUT_MS) failure(token, "renderer_timeout")
                else watch(token)
            }
        }, 1000L)
    }

    fun revoke(digest: String) {
        if (request?.sha256 == digest) failure(generation, "approval_revoked")
    }

    private fun failure(token: Int, code: String) {
        if (disposed || failed || token != generation) return
        failed = true
        clear()
        val failedGeneration = generation
        main.post {
            if (!disposed && failed && generation == failedGeneration) {
                channel.invokeMethod("error", mapOf("code" to code, "message" to "特效渲染不可用，已保留备用图"))
            }
        }
    }

    private fun clear() {
        ++generation
        runCatching { remote?.send(Message.obtain(null, ReadAloudEffectProtocol.DESTROY)) }
        remote = null
        connection?.let { if (bound) runCatching { context.unbindService(it) } }
        connection = null
        bound = false
        initialized = false
        ready = false
        memory?.close()
        memory = null
        surface = null
        frame.removeAllViews()
    }

    override fun getView(): View = frame

    override fun dispose() {
        if (disposed) return
        disposed = true
        clear()
        channel.setMethodCallHandler(null)
        removed(this)
    }

    companion object { private val sequence = AtomicLong() }
}
