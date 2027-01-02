package com.fqapp.fqapp

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine

/** Application-scoped runtime, leased by both the visible host and playback service.
 * All Dart chapter loaders and queues survive Activity recreation, not merely the decoder.
 * Process death is handled separately by the paused disk checkpoint.
 */
internal object PlaybackRuntimeHost {
    private val handler = Handler(Looper.getMainLooper())
    private var sleepShake: SleepShake? = null
    private val runtime = RetainedPlaybackRuntime<FlutterEngine>(
        schedule = { task, delay -> handler.postDelayed(task, delay) },
        cancel = { handler.removeCallbacks(it) },
        dispose = {
            sleepShake?.onCancel(null)
            sleepShake = null
            it.destroy()
        }
    )

    fun attach(owner: Any, context: Context, shellArgs: Array<String>): FlutterEngine =
        runtime.acquire(owner) { FlutterEngine(context.applicationContext, shellArgs) }

    fun installSleepShake(engine: FlutterEngine, context: Context) {
        if (sleepShake != null) return
        val listener = SleepShake(context.applicationContext)
        sleepShake = listener
        io.flutter.plugin.common.EventChannel(engine.dartExecutor.binaryMessenger, "fqapp/sleep_shake")
            .setStreamHandler(listener)
    }

    fun retainForService(owner: Any) { runtime.retainExisting(owner) }
    fun release(owner: Any) = runtime.release(owner)
}
