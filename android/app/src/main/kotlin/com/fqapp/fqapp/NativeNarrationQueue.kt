package com.fqapp.fqapp

import java.io.File

/** Service-owned queue. No Flutter, Activity, Android or network dependency.
 * Every callback, including decoder callbacks, is fenced by a generation.
 * A plan contains text/recipes, never a requirement for pre-rendered audio.
 * Calls and callbacks must run on the same serial executor (Android main).
 */
internal class NativeNarrationQueue(
    private val chapters: Int,
    private val load: (Int) -> Chapter,
    private val audio: Audio,
    private val player: Player,
    private val later: (Long, () -> Unit) -> Cancel,
    private val changed: (State) -> Unit,
) : AutoCloseable {
    fun interface Cancel { fun cancel() }
    data class Clip(val key: String, val start: Int, val end: Int, val recipe: String)
    data class Chapter(val id: String, val title: String, val text: String, val clips: List<Clip>,
        val titleEnd: Int = 0, val pageRanges: List<IntRange> = emptyList(),
        val pageRangesWithTitle: List<IntRange> = pageRanges,
        val pageRangesWithoutTitle: List<IntRange> = pageRanges)
    data class State(
        val chapter: Int, val clip: Int, val positionMs: Long,
        val durationMs: Long, val wantPlay: Boolean, val playing: Boolean,
        val loading: Boolean, val ended: Boolean, val error: String?,
    )
    interface Audio : AutoCloseable {
        /** May complete synchronously on a cache hit. */
        fun obtain(clip: Clip, done: (File?, String?) -> Unit): Cancel
        /** A growing file may need its final validated cache entry for seeking. */
        fun awaitComplete(file: File, done: (File?, String?) -> Unit): Cancel {
            done(file, null)
            return Cancel {}
        }
        /** Complete trusted speech marks can locate page edges before EOF. */
        fun awaitPageTiming(file: File, done: (File?, String?) -> Unit): Cancel = awaitComplete(file, done)
        /** Retain current and next files while pruning the bounded cache. */
        fun retain(keys: Set<String>)
        fun invalidate(key: String) {}
        fun cached(clip: Clip): Boolean = false
        fun timing(clip: Clip, text: String, durationMs: Long): NativeNarrationSpeechTiming? = null
    }
    interface Player : AutoCloseable {
        val positionMs: Long
        val durationMs: Long
        fun play(file: File, positionMs: Long, ready: () -> Unit, ended: () -> Unit, failed: (String) -> Unit)
        fun stop()
    }
    private var generation = 0L
    private var job: Cancel? = null
    private var timeout: Cancel? = null
    private class Prefetch(var cancel: Cancel? = null)
    private val prefetch = mutableMapOf<String, Prefetch>()
    private val prepared = mutableMapOf<String, File>()
    private val prefetchErrors = mutableMapOf<String, String>()
    private var prefetchLimit = 1
    private var bufferStartup = false
    private var needsStartup = false
    private var startupContinuation: (() -> Unit)? = null
    private var pagePause: Cancel? = null
    private var prefetchSuspended = false
    private var prefetchGeneration = 0L
    private var closed = false
    private var chapterIndex = 0
    var boards: NativeNarrationBoards? = null
    private var clipIndex = 0
    private var chapter: Chapter? = null
    private var offsetMs = 0L
    private var duration = 0L
    private var wantPlay = false
    private var playing = false
    private var loading = false
    private var ended = false
    private var error: String? = null
    private var currentFile: File? = null
    private var readByPage = false
    private var skipChapterTitle = false
    private var pageChapterId: String? = null
    private var currentPages: List<IntRange> = emptyList()
    private var pageBoundary: Cancel? = null
    private var waitingForPages = false

    fun updateReadingOptions(readByPage: Boolean, skipChapterTitle: Boolean,
        pageChapterId: String? = null, pageRanges: List<IntRange> = emptyList()) {
        this.readByPage = readByPage
        this.skipChapterTitle = skipChapterTitle
        this.pageChapterId = pageChapterId
        this.currentPages = pageRanges.toList()
        val current = chapter
        if (skipChapterTitle && current != null && current.titleEnd > 0 && current.titleEnd < current.text.length &&
            currentClip()?.end?.let { it <= current.titleEnd } == true) {
            invalidate()
            skipTitleClip()
            loading = false
            if (wantPlay) pump() else publish()
        } else if (waitingForPages && !hasInternalPageBoundary()) {
            invalidate()
            loading = false
            if (wantPlay) pump() else publish()
        } else if (!readByPage && pagePause != null) {
            pagePause?.cancel(); pagePause = null
            if (wantPlay && !playing && !loading) pump()
        } else if (wantPlay && playing && player.durationMs <= 0 && hasInternalPageBoundary() && speechTiming() == null) {
            // A live reflow may introduce a page inside an already growing clip.
            // Keep the played position while waiting for a seekable final file.
            seek(player.positionMs)
        } else armReadPageBoundary(generation)
    }

    fun currentPageRanges(): List<IntRange> = chapter?.let {
        val pages = if (it.id == pageChapterId && currentPages.isNotEmpty()) currentPages
            else if (skipChapterTitle) it.pageRangesWithoutTitle else it.pageRangesWithTitle
        pages.filter { page -> page.first >= 0 && page.last >= page.first && page.last < it.text.length }
    } ?: emptyList()

    private fun skipTitleClip() {
        val current = chapter ?: return
        if (!skipChapterTitle || current.titleEnd <= 0 || current.titleEnd >= current.text.length) return
        while (current.clips.getOrNull(clipIndex)?.end?.let { it <= current.titleEnd } == true) {
            clipIndex++
            offsetMs = 0
            currentFile = null
        }
    }

    private fun atPageEnd(clip: Clip): Boolean = readByPage && currentPageRanges().any {
        it.last + 1 >= clip.end && it.last + 1 < (chapter?.text?.length ?: 0) &&
            it.first < clip.end && chapter!!.text.substring(clip.end, it.last + 1).isBlank()
    }

    private fun hasInternalPageBoundary(): Boolean {
        val clip = currentClip() ?: return false
        return readByPage && currentPageRanges().any { it.last + 1 > clip.start && it.last + 1 < clip.end }
    }

    /** Layout supplies UTF-16 page edges. Audio marks or measured speech locate
     * those edges in an existing clip after a live viewport change. */
    private fun armReadPageBoundary(epoch: Long) {
        pageBoundary?.cancel(); pageBoundary = null
        if (!readByPage || !wantPlay || !playing || closed || generation != epoch) return
        val clip = currentClip() ?: return
        val boundaries = currentPageRanges().asSequence().map { it.last + 1 }
            .filter { it > clip.start && it < clip.end }.toList()
        if (boundaries.isEmpty()) return
        val total = player.durationMs.coerceAtLeast(0)
        val timing = speechTiming()
        val spoken = chapter!!.text.substring(clip.start, clip.end)
        fun pageTime(boundary: Int, durationMs: Long, timing: NativeNarrationSpeechTiming?) =
            timing?.pagePositionMs(boundary - clip.start)
                ?: NativeNarrationSpeechTiming.estimatePagePositionMs(spoken, boundary - clip.start, durationMs)
        if (total <= 0 && timing == null) {
            // An unmarked growing input still needs its actual duration.
            pageBoundary = later(40) { armReadPageBoundary(epoch) }
            return
        }
        val position = player.positionMs.coerceAtLeast(0)
        val edge = boundaries.asSequence()
            .map { boundary ->
                boundary to pageTime(boundary, total, timing)
            }.firstOrNull { (_, target) -> target > position && (total <= 0 || target < total) } ?: return
        fun watch() {
            if (generation != epoch || !wantPlay || !playing || closed || !readByPage) return
            // A retry can retire marks while this timer is armed. Resolve the
            // selected UTF-16 edge again instead of using an earlier response.
            val measured = player.durationMs.coerceAtLeast(0)
            val currentTiming = speechTiming()
            if (measured <= 0 && currentTiming == null) {
                pageBoundary = later(40) { watch() }
                return
            }
            val target = pageTime(edge.first, measured, currentTiming)
            val remaining = target - player.positionMs
            if (remaining > 0) {
                // Media position advances at the clip's playback speed. The
                // shortest checks cover the supported 5x speed near an edge.
                pageBoundary = later((remaining / 5).coerceIn(1, 40)) { watch() }
                return
            }
            offsetMs = player.positionMs.coerceAtLeast(target)
            duration = player.durationMs.coerceAtLeast(0)
            invalidate()
            val pauseEpoch = generation
            loading = false
            publish()
            pagePause = later(180) {
                if (!closed && wantPlay && generation == pauseEpoch) {
                    pagePause = null
                    pump()
                }
            }
        }
        pageBoundary = later(((edge.second - position) / 5).coerceIn(1, 40)) { watch() }
    }

    fun state(): State = State(chapterIndex, clipIndex,
        if (playing) player.positionMs.coerceAtLeast(0) else offsetMs,
        if (playing) player.durationMs.coerceAtLeast(0) else duration,
        wantPlay, playing, loading, ended, error)
    fun currentChapter(): Chapter? = chapter
    fun currentClip(): Clip? = chapter?.clips?.getOrNull(clipIndex)
    private fun speechTiming(): NativeNarrationSpeechTiming? {
        val clip = currentClip() ?: return null
        val text = chapter?.text ?: return null
        return audio.timing(clip, text.substring(clip.start, clip.end), state().durationMs)
    }
    fun currentTextOffset(): Int {
        val clip = currentClip() ?: return chapter?.text?.length ?: 0
        val offset = speechTiming()?.offset(state().positionMs) ?: -1
        return clip.start + offset.coerceAtLeast(0)
    }
    fun seekText(offset: Int): Boolean {
        val clip = currentClip() ?: return false
        if (offset !in clip.start until clip.end) return false
        val timing = speechTiming() ?: return false
        seek(timing.positionMs(offset - clip.start))
        return true
    }

    fun skipParagraph(next: Boolean) {
        val current = chapter ?: return
        val offset = currentTextOffset().coerceIn(0, current.text.length)
        val start = if (offset <= 0) 0 else current.text.lastIndexOf('\n', offset - 1) + 1
        if (!next && start == 0 && chapterIndex > 0) {
            try {
                val previous = load(chapterIndex - 1)
                val lastStart = previous.clips.lastOrNull()?.start ?: 0
                val paragraph = if (lastStart > 0) previous.text.lastIndexOf('\n', lastStart - 1) + 1 else 0
                val lastClip = previous.clips.indexOfFirst { it.end > paragraph }.coerceAtLeast(0)
                open(chapterIndex - 1, lastClip, autoplay = wantPlay)
            } catch (_: Exception) { fail("原生朗读上一章不可用，请重新准备") }
            return
        }
        val target = if (next) {
            current.text.indexOf('\n', offset).takeIf { it >= 0 }?.plus(1) ?: current.text.length
        } else if (start <= 1) 0 else current.text.lastIndexOf('\n', start - 2) + 1
        val targetClip = current.clips.indexOfFirst { it.end > target }
        if (targetClip < 0) {
            if (next && chapterIndex + 1 < chapters) open(chapterIndex + 1, autoplay = wantPlay)
            return
        }
        if (targetClip == clipIndex && seekText(target)) return
        open(chapterIndex, targetClip, autoplay = wantPlay)
    }
    private fun publish() { changed(state()) }

    fun cancelPrefetch() {
        ++prefetchGeneration
        val ahead = prefetch.values.toList(); prefetch.clear()
        ahead.forEach { it.cancel?.cancel() }
        prepared.clear(); prefetchErrors.clear()
        prefetchSuspended = true
        needsStartup = false
        startupContinuation?.invoke()
        audio.retain(setOfNotNull(currentClip()?.key))
    }

    fun configurePreparation(concurrency: Int, bufferStartup: Boolean = true) {
        prefetchLimit = concurrency.coerceIn(1, 16)
        this.bufferStartup = bufferStartup
        if (wantPlay) warmNext()
    }

    fun open(index: Int, clip: Int = 0, positionMs: Long = 0, autoplay: Boolean = true) {
        if (closed) return
        boards?.cancel(unless = if (autoplay) index else -1)
        invalidate()
        currentFile = null
        prepared.clear(); prefetchErrors.clear()
        needsStartup = bufferStartup
        prefetchSuspended = false
        chapter = null
        chapterIndex = index.coerceIn(0, chapters - 1)
        clipIndex = clip.coerceAtLeast(0)
        offsetMs = positionMs.coerceAtLeast(0)
        duration = 0
        error = null
        ended = false
        wantPlay = autoplay
        loading = true
        publish()
        try {
            chapter = load(chapterIndex)
            require(clipIndex <= chapter!!.clips.size) { "保存的段落位置无效" }
            loading = false
            if (wantPlay) pump() else publish()
        } catch (_: Exception) { fail("原生朗读章节计划不可用，请重新准备") }
    }

    fun pause() {
        if (closed) return
        boards?.cancel()
        offsetMs = state().positionMs
        duration = state().durationMs
        wantPlay = false
        invalidate()
        loading = false
        publish()
    }

    fun resume() {
        if (closed || wantPlay || ended) return
        wantPlay = true
        error = null
        pump()
    }

    fun seek(positionMs: Long) {
        if (closed || chapter == null) return
        // A decoder restart must not publish a user pause. The service would
        // release its focus and wake lease while we still intend to play.
        duration = state().durationMs
        invalidate()
        loading = false
        offsetMs = positionMs.coerceAtLeast(0)
        if (wantPlay) pump() else publish()
    }

    private fun invalidate() {
        ++generation
        ++prefetchGeneration
        val pending = job; job = null
        val ahead = prefetch.values.toList(); prefetch.clear()
        timeout?.cancel(); timeout = null
        pagePause?.cancel(); pagePause = null
        pageBoundary?.cancel(); pageBoundary = null
        startupContinuation = null
        waitingForPages = false
        pending?.cancel()
        ahead.forEach { it.cancel?.cancel() }
        playing = false
        player.stop()
    }

    private fun pump() {
        if (closed || !wantPlay) return
        prefetchSuspended = false
        // Empty chapters do not recurse through the call stack.
        try {
            skipTitleClip()
            while (chapter == null || clipIndex >= chapter!!.clips.size) {
                if (chapterIndex + 1 >= chapters) {
                    wantPlay = false; ended = true; loading = false
                    invalidate(); audio.retain(emptySet()); publish(); return
                }
                chapterIndex++
                clipIndex = 0
                offsetMs = 0
                currentFile = null
                chapter = load(chapterIndex)
                needsStartup = bufferStartup
                skipTitleClip()
            }
        } catch (_: Exception) { fail("原生朗读下一章不可用，请重新准备"); return }
        val gate = boards
        if (gate != null && gate.pending(chapterIndex)) {
            // Keep the fallback clip visible and publish loading first. The
            // service can synchronously pause at a chapter sleep deadline.
            val epoch = ++generation
            val requested = chapterIndex
            val offset = currentClip()!!.start
            loading = true
            publish()
            if (closed || !wantPlay || generation != epoch) return
            if (gate.request(requested) { applied ->
                    if (closed || !wantPlay || generation != epoch) return@request
                    if (applied) {
                        try {
                            val updated = load(requested)
                            chapter = updated
                            clipIndex = updated.clips.indexOfFirst { it.end > offset }
                                .takeIf { it >= 0 } ?: updated.clips.size
                            offsetMs = 0
                            currentFile = null
                            prepared.clear()
                            prefetchErrors.clear()
                        } catch (_: Exception) { fail("无法读取更新后的朗读计划"); return@request }
                    }
                    pump()
                }) return
        }
        val clip = currentClip()!!
        audio.retain(prepared.keys + clip.key)
        val epoch = ++generation
        loading = true
        publish()
        if (closed || !wantPlay || generation != epoch) return
        // A stalled synthesis OR decoder prepare must release foreground wake protection.
        timeout?.cancel()
        timeout = later(90_000) {
            if (generation == epoch && wantPlay && !closed) fail("原生朗读起播超时", discardCurrent = currentFile != null)
        }
        fun onPrepared(file: File?, message: String?) {
            if (generation != epoch || !wantPlay || closed) return
            job = null
            if (file == null) { fail(message ?: "音频合成失败"); return }
            currentFile = file
            var completeForPages = false
            fun playFile(source: File) {
            currentFile = source
            try { player.play(source, offsetMs, ready = {
                if (generation == epoch && wantPlay && !closed) {
                    timeout?.cancel(); timeout = null
                    loading = false; playing = true
                    if (!completeForPages && player.durationMs <= 0 && hasInternalPageBoundary() && speechTiming() == null) {
                        seek(player.positionMs)
                    } else { publish(); warmNext(); armReadPageBoundary(epoch) }
                }
            }, ended = {
                if (generation == epoch && wantPlay && !closed) {
                    val pauseAtPage = atPageEnd(clip)
                    invalidate()
                    clipIndex++; offsetMs = 0; duration = 0; currentFile = null
                    if (pauseAtPage) {
                        val pauseEpoch = generation
                        loading = false; publish()
                        pagePause = later(180) {
                            if (!closed && wantPlay && generation == pauseEpoch) {
                                pagePause = null
                                pump()
                            }
                        }
                    } else pump()
                }
            }, failed = {
                if (generation == epoch && !closed) fail(it, discardCurrent = true)
            }) } catch (_: Exception) { if (generation == epoch && !closed) fail("音频播放器无法启动", discardCurrent = true) }
            }
            fun begin() {
                if (!hasInternalPageBoundary() || speechTiming() != null) { playFile(file); return }
                waitingForPages = true
                var completed = false
                val handle = try { audio.awaitPageTiming(file) { complete, failure ->
                    completed = true
                    if (generation == epoch && wantPlay && !closed) {
                        job = null
                        waitingForPages = false
                        if (complete == null) fail(failure ?: "分页朗读音频准备失败")
                        else { completeForPages = true; playFile(complete) }
                    }
                } } catch (_: Exception) { fail("分页朗读音频准备失败"); return }
                if (!completed && generation == epoch) job = handle else handle.cancel()
            }
            if (needsStartup && clip.start < (chapter?.titleEnd ?: 0)) {
                startupContinuation = {
                    if (generation == epoch && wantPlay && !closed) {
                        val prefix = startupPrefix()
                        val failure = prefix.firstNotNullOfOrNull { prefetchErrors[it.key] }
                        if (failure != null) fail(failure)
                        else if (!needsStartup || prefix.all { prepared[it.key]?.isFile == true }) {
                            needsStartup = false; startupContinuation = null; begin()
                        }
                    }
                }
                warmNext()
                startupContinuation?.invoke()
            } else { needsStartup = false; begin() }
        }
        val cached = currentFile ?: prepared.remove(clip.key)
        if ((cached == null || !cached.isFile) && offsetMs > 0 && !audio.cached(clip)) offsetMs = 0
        if (cached != null && cached.isFile) onPrepared(cached, null)
        else {
            var completed = false
            val handle = try { audio.obtain(clip) { file, message -> completed = true; onPrepared(file, message) } }
            catch (_: Exception) { fail("音频合成无法启动"); return }
            if (!completed && generation == epoch) job = handle
            else handle.cancel()
        }
    }

    private fun upcoming(count: Int): List<Clip> {
        val result = mutableListOf<Clip>()
        var index = chapterIndex
        var content = chapter ?: return result
        var item = clipIndex + 1
        try {
            while (result.size < count) {
                val clip = content.clips.getOrNull(item)
                if (clip != null) {
                    if (!skipChapterTitle || content.titleEnd <= 0 || content.titleEnd >= content.text.length ||
                        clip.end > content.titleEnd) result.add(clip)
                    item++
                }
                else {
                    if (++index >= chapters || boards?.pending(index) == true) break
                    content = load(index); item = 0
                }
            }
        } catch (_: Exception) { /* Foreground loading reports an unavailable chapter. */ }
        return result
    }

    private fun startupPrefix(): List<Clip> {
        val current = chapter ?: return emptyList()
        val remaining = current.clips.drop(clipIndex + 1)
        val firstBody = remaining.indexOfFirst { it.end > current.titleEnd }
        return if (firstBody >= 0) remaining.take(firstBody + 1) else remaining
    }

    private fun warmNext() {
        if (!wantPlay || closed || prefetchSuspended) return
        if (playing) boards?.request(chapterIndex + 1)
        val depth = if (needsStartup) maxOf(prefetchLimit, startupPrefix().size) else prefetchLimit
        val next = upcoming(depth)
        val keys = next.mapTo(mutableSetOf()) { it.key }
        val keep = keys + setOfNotNull(currentClip()?.key)
        val abandoned = prefetch.keys.filter { it !in keys }
        abandoned.forEach { prefetch.remove(it)?.cancel?.cancel() }
        prepared.keys.retainAll(keep)
        prefetchErrors.keys.retainAll(keep)
        audio.retain(keep)
        val epoch = prefetchGeneration
        for (clip in next) {
            if (prepared[clip.key]?.isFile == true || prefetch.containsKey(clip.key)) continue
            if (clip.key == currentClip()?.key && currentFile?.isFile == true) {
                prepared[clip.key] = currentFile!!; continue
            }
            prefetchErrors.remove(clip.key)
            val pending = Prefetch()
            prefetch[clip.key] = pending
            val handle = try { audio.obtain(clip) { file, message ->
                if (!closed && wantPlay && prefetchGeneration == epoch && prefetch[clip.key] === pending) {
                    prefetch.remove(clip.key)
                    if (file != null) prepared[clip.key] = file
                    else prefetchErrors[clip.key] = message ?: "预取音频准备失败"
                    startupContinuation?.invoke()
                }
            } } catch (_: Exception) {
                prefetch.remove(clip.key)
                prefetchErrors[clip.key] = "预取音频准备失败"
                startupContinuation?.invoke()
                if (closed || !wantPlay || prefetchGeneration != epoch) return
                continue
            }
            if (prefetch[clip.key] === pending && prefetchGeneration == epoch) pending.cancel = handle
            else handle.cancel()
            if (closed || !wantPlay || prefetchGeneration != epoch) return
        }
    }

    private fun fail(message: String, discardCurrent: Boolean = false) {
        offsetMs = state().positionMs
        wantPlay = false
        invalidate()
        if (discardCurrent) {
            currentFile = null
            currentClip()?.key?.let { key ->
                prepared.remove(key)
                audio.invalidate(key)
            }
        }
        loading = false
        error = message
        publish()
    }

    override fun close() {
        if (closed) return
        boards?.close()
        pause()
        closed = true
        try { player.close() } finally { audio.close() }
    }
}
