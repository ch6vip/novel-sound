package com.fqapp.fqapp

import java.io.File

/** One producer can serve a live decoder, page timing and final-file recovery. */
internal class NativeNarrationAudioInput(
    val key: String,
    val pcm: NativeNarrationGrowingStream,
    val cancel: NativeNarrationQueue.Cancel,
) {
    var published = false
        set(value) { field = value; notifyPageTiming() }
    var completed = false
        private set
    var file: File? = null
        private set
    var error: String? = null
        private set
    private var hasTiming = false
    private val waiting = mutableListOf<(File?, String?) -> Unit>()
    private val pageWaiting = mutableListOf<(File?, String?) -> Unit>()

    /** A completed cache file takes priority over its retained spool. */
    fun reusableFile(): File? = if (completed) file?.takeIf { it.isFile }
        else pcm.file.takeIf { published && !pcm.failed && it.isFile }

    fun timingAvailable(available: Boolean) {
        hasTiming = available
        notifyPageTiming()
    }

    fun awaitComplete(done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
        if (completed) done(file, error) else waiting.add(done)
        return NativeNarrationQueue.Cancel { waiting.remove(done) }
    }

    fun awaitPageTiming(done: (File?, String?) -> Unit): NativeNarrationQueue.Cancel {
        val growing = reusableFile()
        when {
            completed -> done(file, error)
            hasTiming && growing != null -> done(growing, null)
            else -> pageWaiting.add(done)
        }
        return NativeNarrationQueue.Cancel { pageWaiting.remove(done) }
    }

    private fun notifyPageTiming() {
        if (completed || !hasTiming) return
        val growing = reusableFile() ?: return
        val listeners = pageWaiting.toList(); pageWaiting.clear()
        listeners.forEach { it(growing, null) }
    }

    fun complete(file: File?, error: String?) {
        if (completed) return
        completed = true; this.file = file; this.error = error
        val listeners = waiting.toList() + pageWaiting.toList()
        waiting.clear(); pageWaiting.clear()
        listeners.forEach { it(file, error) }
    }
}
