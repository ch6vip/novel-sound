package com.fqapp.fqapp

/** Main-thread leases. A service pins the runtime after its Activity is detached. */
internal class RetainedPlaybackRuntime<T>(
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    private val dispose: (T) -> Unit,
    private val graceMs: Long = 30_000L
) {
    private val owners = mutableSetOf<Any>()
    private var value: T? = null
    private var expiry: Runnable? = null
    private var generation = 0L

    fun acquire(owner: Any, create: () -> T): T {
        val resource = value ?: create().also { value = it }
        expiry?.let(cancel)
        expiry = null
        ++generation
        owners.add(owner)
        return resource
    }

    fun retainExisting(owner: Any): T? = value?.let { acquire(owner) { it } }

    fun release(owner: Any) {
        if (!owners.remove(owner) || owners.isNotEmpty()) return
        val captured = value ?: return
        val epoch = ++generation
        val task = Runnable {
            if (generation != epoch || owners.isNotEmpty() || value !== captured) return@Runnable
            value = null
            expiry = null
            // Clear identity first: plugin teardown may re-enter the service.
            dispose(captured)
        }
        expiry = task
        schedule(task, graceMs)
    }
}
