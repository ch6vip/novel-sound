package com.fqapp.fqapp

import java.io.File
import java.security.MessageDigest

/** Both controlled audio trees share maintenance once the Dart client joins. */
internal object NativeNarrationCache {
    private val audioName = Regex("[a-f0-9]{64}")
    private val scopeName = Regex("book-[a-f0-9]{64}")
    private val streamName = Regex("stream-[a-zA-Z0-9_-]+\\.part")
    private val dartName = Regex("[a-f0-9]{64}(?:\\.retry-[0-9]+-[0-9]+)?\\.(?:mp3|wav|ogg|opus|flac|aac|m4a|webm)")
    private val dartTemporaryName = Regex("[a-f0-9]{64}(?:\\.retry-[0-9]+-[0-9]+)?\\.(?:mp3|wav|ogg|opus|flac|aac|m4a|webm)(?:\\.timing)?\\.[0-9-]+\\.tmp")
    private val lock = Any()
    private val leases = mutableMapOf<String, Set<String>>()
    private val activeStreams = mutableSetOf<String>()
    private val retired = mutableSetOf<String>()
    private data class Budget(val bytes: Long, val externalRoot: File?)
    private val deferredBudgets = mutableMapOf<String, Budget>()
    private val sharedBudgets = mutableMapOf<String, Budget>()
    private const val budgetFile = ".shared-capacity-v1"
    private data class DartOwner(val root: String, val externalRoot: String,
        var pins: Set<String>, var revision: Long, val operations: MutableSet<Long> = mutableSetOf())
    private val dartOwners = mutableMapOf<String, DartOwner>()
    data class Entry(val id: String, val scope: String?, val file: File, val bytes: Long,
        val temporary: Boolean = false, val external: Boolean = false)
    data class Usage(val totalBytes: Long, val bookBytes: Long, val files: Int, val bookFiles: Int, val pinnedBytes: Long) {
        fun toMap() = mapOf("totalBytes" to totalBytes, "bookBytes" to bookBytes, "files" to files,
            "bookFiles" to bookFiles, "pinnedBytes" to pinnedBytes)
    }
    data class Cleared(val removedFiles: Int, val removedBytes: Long, val deferredFiles: Int) {
        fun toMap() = mapOf("removedFiles" to removedFiles, "removedBytes" to removedBytes, "deferredFiles" to deferredFiles)
    }

    fun scope(bookId: String) = "book-" + MessageDigest.getInstance("SHA-256").digest(bookId.toByteArray(Charsets.UTF_8))
        .joinToString("") { "%02x".format(it) }

    /** Persist only the capacity, never leases. Process death releases every decoder. */
    fun configureShared(root: File, externalRoot: File, bytes: Long) = synchronized(lock) {
        require(bytes >= 0)
        val key = root.canonicalPath
        val marker = File(root, budgetFile)
        require(marker.canonicalFile.parentFile == root.canonicalFile)
        if (sharedBudgets[key]?.bytes != bytes || !marker.isFile) {
            check(root.mkdirs() || root.isDirectory)
            val temporary = File(root, "$budgetFile.tmp")
            try {
                java.io.FileOutputStream(temporary).use { output ->
                    output.write(bytes.toString().toByteArray(Charsets.US_ASCII))
                    output.fd.sync()
                }
                // Android 7 has no java.nio.file.Files. POSIX rename also
                // preserves the old marker if publication fails.
                if (android.os.Build.VERSION.SDK_INT >= 26 || File.separatorChar == '\\') {
                    java.nio.file.Files.move(temporary.toPath(), marker.toPath(),
                        java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                        java.nio.file.StandardCopyOption.REPLACE_EXISTING)
                } else {
                    check(temporary.renameTo(marker))
                }
            } finally { if (temporary.exists()) temporary.delete() }
        }
        sharedBudgets[key] = Budget(bytes, externalRoot.canonicalFile)
    }

    private fun sharedBudget(root: File, externalRoot: File?): Budget? {
        if (externalRoot == null) return null
        val key = root.canonicalPath
        sharedBudgets[key]?.let { return it }
        val marker = File(root, budgetFile)
        if (!marker.isFile || marker.length() > 32L || marker.canonicalFile.parentFile != root.canonicalFile) return null
        val bytes = marker.readText(Charsets.US_ASCII).toLongOrNull()?.takeIf { it >= 0 } ?: return null
        return Budget(bytes, externalRoot.canonicalFile).also { sharedBudgets[key] = it }
    }

    private fun dartPins(externalRoot: File, paths: Set<String>): Set<String> {
        require(paths.size <= 100_000)
        val root = externalRoot.canonicalFile
        return paths.mapTo(mutableSetOf()) { path ->
            val file = File(path).canonicalFile
            val parent = file.parentFile
            require(dartName.matches(file.name) && (parent == root || parent != null &&
                scopeName.matches(parent.name) && parent.parentFile == root))
            file.path
        }
    }

    /** Before Dart touches files, temporarily protect its whole tree from native eviction. */
    fun beginDart(root: File, externalRoot: File, owner: String, operation: Long,
        paths: Set<String>, budget: Long) = synchronized(lock) {
        require(owner.isNotEmpty() && owner.length <= 200 && operation >= 0)
        val pins = dartPins(externalRoot, paths)
        configureShared(root, externalRoot, budget)
        val state = dartOwners.getOrPut(owner) {
            DartOwner(root.canonicalPath, externalRoot.canonicalPath, pins, operation)
        }
        require(state.root == root.canonicalPath && state.externalRoot == externalRoot.canonicalPath)
        if (operation >= state.revision) {
            state.revision = operation
            state.pins = pins
        }
        state.operations.add(operation)
    }

    /** Publish the complete pin snapshot before making any Dart file evictable. */
    fun endDart(root: File, externalRoot: File, owner: String, operation: Long,
        paths: Set<String>, budget: Long) = synchronized(lock) {
        val pins = dartPins(externalRoot, paths)
        val state = requireNotNull(dartOwners[owner])
        require(state.root == root.canonicalPath && state.externalRoot == externalRoot.canonicalPath)
        if (operation >= state.revision) {
            state.revision = operation
            state.pins = pins
            configureShared(root, externalRoot, budget)
        }
        state.operations.remove(operation)
        prune(root, budget, externalRoot = externalRoot)
    }

    /** Engine disposal removes stale Dart operations and pins after its players stop. */
    fun releaseDartClient(root: File, client: String) = synchronized(lock) {
        dartOwners.keys.removeAll { it.startsWith("$client/") }
        sharedBudgets[root.canonicalPath]?.let { prune(root, it.bytes, externalRoot = it.externalRoot) }
    }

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

    private fun controlledDirectories(root: File): List<File> = listOf(root) + root.listFiles().orEmpty().filter {
        it.isDirectory && scopeName.matches(it.name) && it.canonicalFile.parentFile == root.canonicalFile
    }

    private fun orphanTiming(root: File, audioPattern: Regex): List<File> = controlledDirectories(root).flatMap { directory ->
        directory.listFiles().orEmpty().filter {
            it.isFile && it.canonicalFile.parentFile == directory.canonicalFile &&
                it.name.endsWith(".timing") && audioPattern.matches(it.name.removeSuffix(".timing")) &&
                !File(directory, it.name.removeSuffix(".timing")).isFile
        }
    }

    private fun remainingTiming(file: File): Long {
        val timing = File(file.parentFile, "${file.name}.timing")
        return if (timing.isFile && timing.canonicalFile.parentFile == file.canonicalFile.parentFile) timing.length() else 0L
    }

    private fun delete(entry: Entry, remove: (File) -> Boolean = { it.delete() }, strict: Boolean = false): Boolean {
        // Registered growth files may still have a producer or decoder.
        if (entry.temporary && entry.file.canonicalPath in activeStreams) return false
        if (!remove(entry.file) && entry.file.exists()) return false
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
        val orphan = orphanTiming(root, audioName)
        val pinned = leases.values.flatten().toSet()
        Usage(entries.sumOf { it.bytes } + orphan.sumOf { it.length() },
            book.sumOf { it.bytes } + orphan.filter { scope != null && it.parentFile.name == scope }.sumOf { it.length() },
            entries.size, book.size,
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

    fun prune(root: File, budget: Long, pins: Set<String> = emptySet(), externalRoot: File? = null,
        remove: (File) -> Boolean = { it.delete() }): Set<String> = synchronized(lock) {
        // A coordinated client registers before filesystem work and publishes
        // its pins before leaving. Both trees then share this single scan and
        // deletion pass, instead of each spending an obsolete remainder.
        val coordinated = sharedBudget(root, externalRoot)
        val shared = coordinated ?: Budget(budget.coerceAtLeast(0), externalRoot)
        val limit = if (coordinated != null) shared.bytes else
            (shared.bytes - (externalRoot?.let(::dartBytes) ?: 0L)).coerceAtLeast(0)
        val owners = dartOwners.values.filter { it.root == root.canonicalPath }
        val writingDart = owners.any { it.operations.isNotEmpty() }
        orphanTiming(root, audioName).forEach { remove(it) }
        if (coordinated != null && externalRoot != null && !writingDart) {
            orphanTiming(externalRoot, dartName).forEach { remove(it) }
        }
        val dart = if (coordinated != null && externalRoot != null) dartEntries(externalRoot) else emptyList()
        val entries = files(root) + dart
        val pinned = pins + leases.values.flatten() + owners.flatMap { it.pins }
        val removed = mutableSetOf<String>()
        var total = entries.sumOf { it.bytes } + orphanTiming(root, audioName).sumOf { it.length() } +
            if (coordinated != null && externalRoot != null) orphanTiming(externalRoot, dartName).sumOf { it.length() } else 0L
        for (entry in entries.sortedWith(compareBy<Entry> { it.file.lastModified() }.thenBy { it.file.path })) {
            if (entry.external && writingDart || entry.file.canonicalPath in activeStreams ||
                entry.id in pins || entry.file.canonicalPath in pinned) continue
            if (!entry.temporary && total <= limit && entry.file.canonicalPath !in retired) continue
            if (delete(entry, remove)) {
                if (!entry.external) removed.add(entry.id)
                total -= entry.bytes - remainingTiming(entry.file)
            }
        }
        if (coordinated != null && externalRoot != null && !writingDart) {
            for (directory in controlledDirectories(externalRoot)) directory.listFiles().orEmpty().filter {
                it.isFile && it.canonicalFile.parentFile == directory.canonicalFile &&
                    dartTemporaryName.matches(it.name)
            }.forEach { remove(it) }
        }
        // Failed deletion also leaves maintenance pending. Never claim that
        // a stale byte snapshot met the limit when the file is still present.
        if (total > limit) deferredBudgets[root.canonicalPath] = shared
        else deferredBudgets.remove(root.canonicalPath)
        removed
    }

    private fun dartEntries(root: File): List<Entry> {
        val canonical = root.canonicalFile
        fun direct(directory: File, scope: String?) = directory.listFiles().orEmpty().filter {
            it.isFile && it.canonicalFile.parentFile == directory.canonicalFile && dartName.matches(it.name)
        }.map { file ->
            val timing = File(directory, "${file.name}.timing")
            val bytes = file.length() + if (timing.isFile && timing.canonicalFile.parentFile == directory.canonicalFile) timing.length() else 0L
            Entry("dart:${if (scope == null) file.name else "$scope/${file.name}"}", scope, file, bytes, external = true)
        }
        return direct(root, null) + root.listFiles().orEmpty().filter {
            it.isDirectory && scopeName.matches(it.name) && it.canonicalFile.parentFile == canonical
        }.flatMap { direct(it, it.name) }
    }

    /** Legacy owners can still count the Dart tree without claiming its leases. */
    fun dartBytes(root: File): Long = dartEntries(root).sumOf { it.bytes } + orphanTiming(root, dartName).sumOf { it.length() }
}
