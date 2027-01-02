package com.fqapp.fqapp.readaloud

import android.os.Handler
import android.os.Looper
import android.view.Choreographer

/** The process main looper owns vsync. All GL work stays on the render handler. */
internal class ReadAloudFrameScheduler(
    private val renderHandler: () -> Handler?,
    private val render: (Long) -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())
    private val dispatchLock = Any()
    private var running = false
    private var stopped = false
    private var framePosted = false
    private var inFlight = false

    // Only the main thread reads or writes this instance.
    private var choreographer: Choreographer? = null
    private val frameCallback = Choreographer.FrameCallback(::dispatchFrame)

    fun start() {
        val start = synchronized(dispatchLock) {
            if (stopped || running) false else {
                running = true
                true
            }
        }
        if (start) onMain(::postNextFrame)
    }

    fun stop() {
        // Serialize this flag with posting render work. Once stop returns, no
        // producer can enqueue another render frame behind GL teardown.
        synchronized(dispatchLock) {
            stopped = true
            running = false
        }
        onMain {
            choreographer?.removeFrameCallback(frameCallback)
            choreographer = null
            synchronized(dispatchLock) { framePosted = false }
        }
    }

    private fun postNextFrame() {
        val post = synchronized(dispatchLock) {
            if (!running || stopped || framePosted || inFlight) false else {
                framePosted = true
                true
            }
        }
        if (!post) return
        val scheduler = choreographer ?: Choreographer.getInstance().also {
            choreographer = it
        }
        scheduler.postFrameCallback(frameCallback)
    }

    private fun dispatchFrame(frameTimeNanos: Long) {
        synchronized(dispatchLock) {
            framePosted = false
            if (!running || stopped || inFlight) return
            val handler = renderHandler() ?: return
            inFlight = true
            if (!handler.post {
                    try {
                        val active = synchronized(dispatchLock) { running && !stopped }
                        if (active) render(frameTimeNanos)
                    } finally {
                        synchronized(dispatchLock) { inFlight = false }
                        // Schedule the next vsync only after this frame completes.
                        // A slow renderer therefore never accumulates frame tasks.
                        onMain(::postNextFrame)
                    }
                }) {
                inFlight = false
                running = false
            }
        }
    }

    private fun onMain(action: () -> Unit) {
        if (Looper.myLooper() === main.looper) action() else main.post { action() }
    }
}
