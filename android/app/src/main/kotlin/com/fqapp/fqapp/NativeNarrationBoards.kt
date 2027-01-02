package com.fqapp.fqapp

/** Optional session only. A snapshot exposes one chapter at a time to the
 * consenting runtime. It never publishes model settings or book text to a
 * second engine. Normal plans have no coordinator or Flutter lease. */
internal class NativeNarrationBoards(
    private val count: Int,
    private val needed: (Int) -> Boolean,
    private val commit: (Int, Int) -> Boolean,
    private val later: (Long, () -> Unit) -> NativeNarrationQueue.Cancel,
) : AutoCloseable {
    private var token = 0
    private var index = -1
    // A pause or seek cancels a token, not the chapter. Only terminal
    // decisions count towards releasing the retained runtime.
    private val finished = mutableSetOf<Int>()
    private val total = (0 until count).count(needed)
    val complete: Boolean get() = closed || index < 0 && finished.size >= total
    private var waiter: ((Boolean) -> Unit)? = null
    private var timeout: NativeNarrationQueue.Cancel? = null
    private var deadline = 0L
    private var closed = false
    var revision = 0
        private set
    var warning: String? = null
        private set

    fun snapshot(): Map<String, Any?> = mapOf(
        "boardToken" to token.takeIf { index >= 0 },
        "boardChapter" to index.takeIf { it >= 0 },
        "boardRevision" to revision,
        "boardComplete" to complete,
        "boardWarning" to warning,
    )

    fun pending(chapter: Int): Boolean = !closed && chapter in 0 until count &&
        (index == chapter || chapter !in finished && needed(chapter))

    fun request(chapter: Int, done: ((Boolean) -> Unit)? = null): Boolean {
        if (!pending(chapter)) return false
        if (chapter == index) {
            if (done != null) waiter = done
            return true
        }
        if (index >= 0 && done == null) return false
        cancel()
        index = chapter
        val expected = ++token
        waiter = done
        renew(chapter, expected)
        return true
    }

    // A confirmed chapter can require several model calls. Each active
    // window gets its own timeout, even after prefetch becomes playback.
    fun renew(chapter: Int, request: Int) {
        if (closed || chapter < 0 || chapter != index || request != token) return
        timeout?.cancel()
        val epoch = ++deadline
        timeout = later(90_000) {
            if (epoch == deadline) finish(chapter, request, "timeout")
        }
    }

    fun finish(chapter: Int, request: Int, status: String): Boolean {
        if (closed || chapter < 0 || chapter != index || request != token) return false
        finished.add(chapter)
        val applied = status == "ready" && runCatching { commit(chapter, request) }.getOrDefault(false)
        if (applied) revision++
        warning = when {
            applied -> null
            status == "windows" -> "长章需另行确认分段请求，本章沿用原配音"
            status == "limit" -> "已达到本章确认的分镜请求上限，沿用原配音"
            status == "timeout" -> "分镜生成超时，本章沿用原配音"
            else -> "未能生成分镜，本章沿用原配音"
        }
        val resume = waiter
        cancel()
        resume?.invoke(applied)
        return true
    }

    fun cancel(unless: Int = -1) {
        if (index == unless) return
        timeout?.cancel()
        timeout = null
        index = -1
        waiter = null
    }

    fun revoke() {
        if (closed) return
        warning = "已停止后台分镜，未生成的章节沿用原配音"
        val resume = waiter
        close()
        resume?.invoke(false)
    }

    override fun close() {
        closed = true
        cancel()
    }
}
