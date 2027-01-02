package com.fqapp.fqapp

/** Monotonic deadline and absolute chapter target, owned by the playback session. */
internal class NativeNarrationSleep(private val now: () -> Long) {
    private var deadlineMs: Long? = null
    var chapter: Int = -1
        private set

    fun restore(deadlineMs: Long?, chapter: Int) {
        this.deadlineMs = deadlineMs
        this.chapter = chapter
    }

    fun set(remainingMs: Long, chapter: Int) = restore(
        if (remainingMs < 0) null else now() + remainingMs,
        chapter,
    )

    val remainingMs: Long get() = deadlineMs?.let { (it - now()).coerceAtLeast(0) } ?: 0

    fun consumeIfDue(currentChapter: Int? = null): Boolean {
        val due = deadlineMs?.let { now() >= it } == true ||
            currentChapter != null && chapter >= 0 && currentChapter >= chapter
        if (due) restore(null, -1)
        return due
    }

    fun completed() {
        if (chapter >= 0) restore(null, -1)
    }
}
