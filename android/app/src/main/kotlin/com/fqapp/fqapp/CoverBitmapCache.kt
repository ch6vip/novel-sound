package com.fqapp.fqapp

/** Only the selected book may publish a bitmap. All mutations run on the
 * main thread. The worker checks the generation before starting queued I/O.
 */
internal class CoverBitmapCache<T> {
    class Request(val url: String, val attempt: Int = 0) {
        val delayMs: Long get() = when (attempt) {
            1 -> 1_000L
            2 -> 4_000L
            else -> 0L
        }
    }

    private var url: String? = null
    @Volatile private var pending: Request? = null
    var value: T? = null
        private set

    // Repeated progress notifications never restart a download, even after
    // retries are exhausted. Switching A -> B -> A creates a new identity.
    fun select(candidate: String): Request? {
        if (candidate == url) return null
        url = candidate
        value = null
        pending = if (candidate.isBlank()) null else Request(candidate)
        return pending
    }

    fun isCurrent(request: Request) = request === pending

    fun retry(request: Request): Request? {
        if (!isCurrent(request) || request.attempt >= 2) return null
        val next = Request(request.url, request.attempt + 1)
        pending = next
        return next
    }

    fun accept(request: Request, bitmap: T?): Boolean {
        if (!isCurrent(request)) return false
        pending = null
        value = bitmap
        return true
    }
}
