package com.fqapp.fqapp

import org.junit.Assert.*
import org.junit.Test

class RetainedPlaybackRuntimeTest {
    private val pending = mutableListOf<Runnable>()
    private val disposed = mutableListOf<Any>()
    private val runtime = RetainedPlaybackRuntime<Any>(
        schedule = { task, delay -> assertEquals(30_000L, delay); pending.add(task) },
        cancel = {}, // Deliberately deliver cancelled callbacks to exercise stale generations.
        dispose = { disposed.add(it) }
    )

    @Test fun serviceRetainsEntireRuntimeAcrossActivityReplacement() {
        val firstActivity = Any()
        val service = Any()
        val engine = runtime.acquire(firstActivity) { Any() }
        assertSame(engine, runtime.retainExisting(service))
        runtime.release(firstActivity)
        assertTrue(pending.isEmpty())
        val secondActivity = Any()
        assertSame(engine, runtime.acquire(secondActivity) { error("must reconnect") })
        runtime.release(service)
        assertTrue(pending.isEmpty())
        runtime.release(secondActivity)
        pending.single().run()
        assertEquals(listOf(engine), disposed)
    }

    @Test fun expiredActivityCallbackCannotDestroyAReconnectedRuntime() {
        val activity = Any()
        val engine = runtime.acquire(activity) { Any() }
        runtime.release(activity)
        val reconnect = Any()
        assertSame(engine, runtime.acquire(reconnect) { error("must reuse") })
        pending.single().run()
        assertTrue(disposed.isEmpty())
        runtime.release(activity) // Duplicate old-host cleanup is harmless.
        assertTrue(disposed.isEmpty())
    }

    @Test fun serviceExitWithoutActivityDisposesOnceAfterCleanupGrace() {
        val activity = Any()
        val service = Any()
        val engine = runtime.acquire(activity) { Any() }
        runtime.retainExisting(service)
        runtime.release(activity)
        runtime.release(service)
        pending.single().run()
        pending.single().run()
        runtime.release(service)
        assertEquals(listOf(engine), disposed)
        assertNull(runtime.retainExisting(Any()))
    }

    @Test fun failedCreationDoesNotLeaveAnOwnerBlockingLaterCleanup() {
        try { runtime.acquire(Any()) { error("failed initialization") } } catch (_: IllegalStateException) {}
        val host = Any()
        val engine = runtime.acquire(host) { Any() }
        runtime.release(host)
        pending.single().run()
        assertEquals(listOf(engine), disposed)
    }

    @Test fun newForegroundServiceCancelsPendingRuntimeDisposal() {
        val activity = Any()
        val engine = runtime.acquire(activity) { Any() }
        runtime.release(activity)
        assertSame(engine, runtime.retainExisting(Any()))
        pending.single().run()
        assertTrue(disposed.isEmpty())
    }
}
