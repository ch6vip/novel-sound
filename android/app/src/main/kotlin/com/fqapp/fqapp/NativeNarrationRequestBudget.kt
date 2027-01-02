package com.fqapp.fqapp

/** Source budgets are shared by all parallel producers and use monotonic time. */
internal class NativeNarrationRequestBudget(private val clock: () -> Long = { System.nanoTime() / 1_000_000 }) {
    private data class Window(val until: Long, val limit: Int, val period: Int, var used: Int)
    private val windows = mutableMapOf<String, Window>()

    @Synchronized fun delay(source: String, count: Int, milliseconds: Int): Long {
        if (source.isEmpty() || count <= 0 || milliseconds <= 0) return 0
        val now = clock()
        val window = windows[source]
        if (window == null || now >= window.until || window.limit != count || window.period != milliseconds) {
            windows.entries.removeAll { now >= it.value.until }
            windows[source] = Window(now + milliseconds, count, milliseconds, 1)
            return 0
        }
        if (window.used < count) { window.used++; return 0 }
        return (window.until - now).coerceAtLeast(1)
    }

    fun await(source: String, count: Int, milliseconds: Int, cancelled: () -> Boolean) {
        while (true) {
            if (cancelled() || Thread.currentThread().isInterrupted) throw java.util.concurrent.CancellationException()
            val remaining = delay(source, count, milliseconds)
            if (remaining == 0L) return
            Thread.sleep(minOf(50L, remaining))
        }
    }

    companion object { val shared = NativeNarrationRequestBudget() }
}
