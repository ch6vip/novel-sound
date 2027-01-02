package com.fqapp.fqapp

import java.io.File
import java.security.MessageDigest

/** Only controlled native audio entries participate. Other audio trees are read-only. */
internal object NativeNarrationCache {
    private val audioName = Regex("[a-f0-9]{64}")
    private val scopeName = Regex("book-[a-f0-9]{64}")
    private val streamName = Regex("stream-[a-zA-Z0-9_-]+\\.part")
    private val dartName = Regex("[a-f0-9]{64}(?:\\.retry-[0-9]+-[0-9]+)?\\.(?:mp3|wav|ogg|opus|flac|aac|m4a|webm)")
    private val lock = Any()
    private val leases = mutableMapOf<String, Set<String>>()
    private val activeStreams = mutableSetOf<String>()
    private val retired = mutableSetOf<String>()
    private data class Budget(val bytes: Long, val externalRoot: File?)
    private val deferredBudgets = mutableMapOf<String, Budget>()
    data class Entry(val id: String, val scope: String?, val file: File, val bytes: Long,
        val temporary: Boolean = false)
    data class Usage(val totalBytes: Long, val bookBytes: Long, val files: Int, val bookFiles: Int, val pinnedBytes: Long) {
        fun toMap() = mapOf("totalBytes" to totalBytes, "bookBytes" to bookBytes, "files" to files,
            "bookFiles" to bookFiles, "pinnedBytes" to pinnedBytes)
    }
    data class Cleared(val removedFiles: Int, val removedBytes: Long, val deferredFiles: Int) {
        fun toMap() = mapOf("removedFiles" to removedFiles, "removedBytes" to removedBytes, "deferredFiles" to deferredFiles)
    }

    fun scope(bookId: String) = "book-" + MessageDigest.getInstance("SHA-256").digest(bookId.toByteArray(Charsets.UTF_8))
        .joinToString("") { "%02x".format(it) }

    /** Creation and registration share the maintenance lock, including worker-thread producers. */
    fun createStream(root: File, scope: String): File = synchronized(lock) {
        require(scopeName.matches(scope))
        val directory = File(root, scope)
        require(directory.canonicalFile.parentFile == root.canonicalFile)
        directory.mkdirs()
        File.createTempFile("stream-", ".part", directory).also { activeStreams.add(it.canonicalPath) }
    }

    /** Call after closing the producer and every reader of this spool. */
    fun releaseStream(file: File) = synchronized(lock) {
        val path = file.canonicalPath
        if (!activeStreams.remove(path)) return@synchronized
        val directory = file.canonicalFile.parentFile
        if (directory != null && scopeName.matches(directory.name)) {
            val root = directory.parentFile
            if (root != null) {
                if (path in retired && leases.values.none { path in it }) {
                    if (file.exists()) delete(Entry("${directory.name}/${file.name}", directory.name, file, file.length(), true))
                    else retired.remove(path)
                }
                deferredBudgets[root.canonicalPath]?.let { prune(root, it.bytes, externalRoot = it.externalRoot) }
            }
        }
    }

    /** Process death clears registrations, so another book can reclaim abandoned growth files. */
    fun cleanupOrphanStreams(root: File) = synchronized(lock) {
        files(root).filter { it.temporary && it.file.canonicalPath !in activeStreams }.forEach { delete(it) }
    }

    private fun files(root: File): List<Entry> {
        val canonical = root.canonicalFile
        fun direct(directory: File, scope: String?): List<Entry> {
            val parent = directory.canonicalFile
            return directory.listFiles().orEmpty().filter {
                it.isFile && it.canonicalFile.parentFile == parent &&
                    (audioName.matches(it.name) || scope != null && streamName.matches(it.name))
            }.map { file ->
                val temporary = streamName.matches(file.name)
                val timing = File(directory, "${file.name}.timing")
                val timingBytes = if (!temporary && timing.isFile && timing.canonicalFile.parentFile == parent) timing.length() else 0L
                Entry(if (scope == null) file.name else "$scope/${file.name}", scope, file, file.length() + timingBytes, temporary)
            }
        }
        return direct(root, null) + root.listFiles().orEmpty().filter {
            it.isDirectory && scopeName.matches(it.name) && it.canonicalFile.parentFile == canonical
        }.flatMap { direct(it, it.name) }
    }

    private fun delete(entry: Entry, remove: (File) -> Boolean = { it.delete() }, strict: Boolean = false): Boolean {
        // Registered growth files may still have a producer or decoder.
        if (entry.temporary && entry.file.canonicalPath in activeStreams) return false
        if (!remove(entry.file)) return false
        val timing = File(entry.file.parentFile, "${entry.file.name}.timing")
        if (timing.isFile && timing.canonicalFile.parentFile == entry.file.canonicalFile.parentFile &&
            !remove(timing) && strict && timing.exists()) throw java.io.IOException("无法清理朗读时间标记")
        retired.remove(entry.file.canonicalPath)
        return true
    }

    fun retain(root: File, owner: String, scope: String, keys: Set<String>) = synchronized(lock) {
        val previous = leases[owner].orEmpty()
        val directory = File(root, scope).apply { mkdirs() }
        require(scopeName.matches(scope) && directory.canonicalFile.parentFile == root.canonicalFile)
        for (key in keys.filter { audioName.matches(it) }) {
            val legacy = File(root, key)
            val destination = File(directory, key)
            if (!destination.exists() && legacy.isFile && legacy.canonicalFile.parentFile == root.canonicalFile && legacy.renameTo(destination)) {
                File(root, "$key.timing").renameTo(File(directory, "$key.timing"))
            }
        }
        if (keys.isEmpty()) leases.remove(owner) else leases[owner] = keys.mapTo(mutableSetOf()) { File(root, "$scope/$it").canonicalPath }
        val pinned = leases.values.flatten().toSet()
        files(root).filter { it.file.canonicalPath in retired && it.file.canonicalPath !in pinned }.forEach { delete(it) }
        // An in-flight clip may have been cancelled before it had a file.
        retired.removeAll { it !in pinned && !File(it).exists() }
        if (previous.any { it !in pinned }) deferredBudgets[root.canonicalPath]?.let {
            prune(root, it.bytes, externalRoot = it.externalRoot)
        }
    }

    fun usage(root: File, scope: String? = null): Usage = synchronized(lock) {
        val entries = files(root)
        val book = entries.filter { it.scope == scope && scope != null }
        val pinned = leases.values.flatten().toSet()
        Usage(entries.sumOf { it.bytes }, book.sumOf { it.bytes }, entries.size, book.size,
            entries.filter { it.file.canonicalPath in activeStreams || it.file.canonicalPath in pinned }.sumOf { it.bytes })
    }

    fun clearBook(root: File, scope: String, remove: (File) -> Boolean = { it.delete() }): Cleared = synchronized(lock) {
        val pinned = leases.values.flatten().toSet()
        // The queue leases a destination before the first PCM frame. Clear
        // must also retire a final file published *after* this snapshot.
        val directory = File(root, scope).canonicalFile
        retired.addAll(pinned.filter { File(it).parentFile == directory })
        var count = 0; var bytes = 0L; var deferred = 0
        for (entry in files(root).filter { it.scope == scope }) {
            retired.add(entry.file.canonicalPath)
            if (entry.temporary && entry.file.canonicalPath in activeStreams) { deferred++; continue }
            if (entry.file.canonicalPath in pinned) deferred++
            else if (delete(entry, remove, strict = true)) { count++; bytes += entry.bytes }
            else if (entry.file.exists()) throw java.io.IOException("无法清理后台朗读音频")
        }
        Cleared(count, bytes, deferred)
    }

    fun prune(root: File, budget: Long, pins: Set<String> = emptySet(), externalRoot: File? = null): Set<String> = synchronized(lock) {
        // The other engine may publish or evict files before our leases end.
        // Remember the shared limit, then take a fresh external snapshot on
        // deferred maintenance instead of retaining an obsolete remainder.
        val shared = Budget(budget.coerceAtLeast(0), externalRoot)
        val limit = (shared.bytes - (externalRoot?.let(::dartBytes) ?: 0L)).coerceAtLeast(0)
        val entries = files(root)
        val pinned = pins + leases.values.flatten()
        val removed = mutableSetOf<String>()
        var total = entries.sumOf { it.bytes }
        for (entry in entries.sortedBy { it.file.lastModified() }) {
            if (entry.file.canonicalPath in activeStreams || entry.id in pins || entry.file.canonicalPath in pinned) continue
            if (!entry.temporary && total <= limit && entry.file.canonicalPath !in retired) continue
            if (delete(entry)) { removed.add(entry.id); total -= entry.bytes }
        }
        val directories = listOf(root) + root.listFiles().orEmpty().filter {
            it.isDirectory && scopeName.matches(it.name) && it.canonicalFile.parentFile == root.canonicalFile
        }
        for (directory in directories) directory.listFiles().orEmpty().filter {
            it.isFile && it.canonicalFile.parentFile == directory.canonicalFile &&
                it.name.endsWith(".timing") && audioName.matches(it.name.removeSuffix(".timing"))
        }.forEach { if (!File(directory, it.name.removeSuffix(".timing")).isFile) it.delete() }
        // Only a protected overrun needs maintenance when its leases end.
        // Ordinary playback releases must not repeat a full cache scan.
        val protected = entries.any {
            it.file.canonicalPath in activeStreams || it.id in pins || it.file.canonicalPath in pinned
        }
        if (total > limit && protected) deferredBudgets[root.canonicalPath] = shared
        else deferredBudgets.remove(root.canonicalPath)
        removed
    }

    /** Counts the existing Dart cache without deleting or changing any entry. */
    fun dartBytes(root: File): Long {
        val canonical = root.canonicalFile
        fun count(directory: File) = directory.listFiles().orEmpty().filter {
            it.isFile && it.canonicalFile.parentFile == directory.canonicalFile && dartName.matches(it.name)
        }.sumOf { file ->
            val timing = File(directory, "${file.name}.timing")
            file.length() + if (timing.isFile && timing.canonicalFile.parentFile == directory.canonicalFile) timing.length() else 0L
        }
        return count(root) + root.listFiles().orEmpty().filter {
            it.isDirectory && scopeName.matches(it.name) && it.canonicalFile.parentFile == canonical
        }.sumOf(::count)
    }
}
