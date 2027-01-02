package com.fqapp.fqapp.readaloud

import android.app.ActivityManager
import android.content.Context
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

internal enum class ListeningFireStyle { GODFIRE, INFERNO, RIFT }
internal enum class ListeningFluidType { SMOKE, WATER, EDGE }

/** Built-in renderers only. This plugin never opens or executes imported DEX. */
class ReadAloudBackgroundPlugin : FlutterPlugin {
    private var factory: BackgroundFactory? = null
    private var capabilities: MethodChannel? = null
    private var motionEvents: EventChannel? = null
    private var motionEnvironment: ReadAloudMotionEnvironment? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val next = BackgroundFactory(binding.binaryMessenger)
        check(binding.platformViewRegistry.registerViewFactory(VIEW_TYPE, next)) {
            "Read-aloud background view is already registered"
        }
        factory = next
        motionEnvironment = ReadAloudMotionEnvironment(binding.applicationContext).also { environment ->
            motionEvents = EventChannel(binding.binaryMessenger, "$VIEW_TYPE/motion").also { it.setStreamHandler(environment) }
        }
        capabilities = MethodChannel(binding.binaryMessenger, "fqapp/read_aloud_background").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "recommendedTimeout") {
                    val manager = binding.applicationContext.getSystemService(Context.ACCESSIBILITY_SERVICE) as? android.view.accessibility.AccessibilityManager
                    val timeout = if (android.os.Build.VERSION.SDK_INT >= 29 && manager != null) {
                        manager.getRecommendedTimeoutMillis(5000,
                            android.view.accessibility.AccessibilityManager.FLAG_CONTENT_TEXT or
                                android.view.accessibility.AccessibilityManager.FLAG_CONTENT_ICONS or
                                android.view.accessibility.AccessibilityManager.FLAG_CONTENT_CONTROLS)
                    } else 5000
                    result.success(timeout)
                } else if (call.method == "available") {
                    val manager = binding.applicationContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                    val fluid = (call.arguments as? Map<*, *>)?.get("effect") == "fluid"
                    result.success((manager?.deviceConfigurationInfo?.reqGlEsVersion ?: 0) >= 0x30000 && (!fluid || manager?.isLowRamDevice != true))
                } else result.notImplemented()
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        factory?.release()
        factory = null
        capabilities?.setMethodCallHandler(null)
        capabilities = null
        motionEnvironment?.close()
        motionEnvironment = null
        motionEvents?.setStreamHandler(null)
        motionEvents = null
    }

    companion object { const val VIEW_TYPE = "fqapp/read_aloud_background" }
}

private class BackgroundFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    private val views = mutableSetOf<BackgroundView>()

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val view = BackgroundView(context, messenger, viewId) { views.remove(it) }
        views.add(view)
        view.update(args as? Map<*, *> ?: emptyMap<Any, Any>())
        return view
    }

    fun release() { views.toList().forEach { it.dispose() }; views.clear() }
}

private class BackgroundView(
    private val context: Context,
    messenger: BinaryMessenger,
    id: Int,
    private val removed: (BackgroundView) -> Unit,
) : PlatformView {
    private val frame = FrameLayout(context).apply { setBackgroundColor(Color.TRANSPARENT) }
    private val channel = MethodChannel(messenger, "fqapp/read_aloud_background/$id")
    private val main = Handler(Looper.getMainLooper())
    private var fire: ListeningFireTextureView? = null
    private var fluid: ListeningFluidTextureView? = null
    private var disposed = false
    private var generation = 0

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "update") {
                if (!disposed) update(call.arguments as? Map<*, *> ?: emptyMap<Any, Any>())
                result.success(null)
            } else result.notImplemented()
        }
    }

    private fun failure(token: Int, message: String) {
        main.post {
            if (!disposed && generation == token) {
                clear()
                channel.invokeMethod("error", mapOf("message" to message))
            }
        }
    }

    fun update(parameters: Map<*, *>) {
        if (disposed) return
        val effect = parameters["effect"] as? String ?: "flame"
        val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        if ((manager?.deviceConfigurationInfo?.reqGlEsVersion ?: 0) < 0x30000 ||
            (effect == "fluid" && manager?.isLowRamDevice == true)) {
            failure(generation, "设备不支持此原生动效，已使用跨平台效果")
            return
        }
        val intensity = (parameters["intensity"] as? Number)?.toInt()?.coerceIn(0, 100) ?: 40
        val color = (parameters["color"] as? Number)?.toInt() ?: 0xffff5018.toInt()
        if (effect == "flame") {
            if (fire == null) {
                clear()
                val token = generation
                fire = ListeningFireTextureView(context) { failure(token, it) }.also {
                    frame.addView(it, FrameLayout.LayoutParams(-1, -1))
                }
            }
            val style = runCatching { ListeningFireStyle.valueOf((parameters["fireStyle"] as? String ?: "godfire").uppercase()) }.getOrDefault(ListeningFireStyle.GODFIRE)
            fire?.update(style, intensity, color, parameters["colorMode"] != "original")
        } else if (effect == "fluid") {
            if (fluid == null) {
                clear()
                val token = generation
                fluid = ListeningFluidTextureView(context) { failure(token, it) }.also {
                    frame.addView(it, FrameLayout.LayoutParams(-1, -1))
                }
            }
            val type = runCatching { ListeningFluidType.valueOf((parameters["fluidStyle"] as? String ?: "smoke").uppercase()) }.getOrDefault(ListeningFluidType.SMOKE)
            fluid?.update(type, intensity)
            val paint = if (parameters["colorMode"] == "original") null else Paint().apply {
                val r = Color.red(color) / 255f * 1.6f
                val g = Color.green(color) / 255f * 1.6f
                val b = Color.blue(color) / 255f * 1.6f
                colorFilter = ColorMatrixColorFilter(ColorMatrix(floatArrayOf(
                    .299f*r, .587f*r, .114f*r, 0f, 0f,
                    .299f*g, .587f*g, .114f*g, 0f, 0f,
                    .299f*b, .587f*b, .114f*b, 0f, 0f,
                    0f, 0f, 0f, 1f, 0f,
                )))
            }
            fluid?.setLayerType(View.LAYER_TYPE_HARDWARE, paint)
        } else failure(generation, "原生动效类型不受支持")
    }

    private fun clear() {
        ++generation
        fire?.release(); fire = null
        fluid?.release(); fluid = null
        frame.removeAllViews()
    }

    override fun getView(): View = frame

    override fun dispose() {
        if (disposed) return
        disposed = true
        channel.setMethodCallHandler(null)
        clear()
        removed(this)
    }
}
