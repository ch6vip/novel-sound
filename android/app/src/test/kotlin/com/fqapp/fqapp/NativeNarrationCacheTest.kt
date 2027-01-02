package com.fqapp.fqapp

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationCacheTest {
    @Test fun deferredSharedBudgetRecountsTheOtherEngineAfterItsCacheShrinks() = withCache { root ->
        val scope = NativeNarrationCache.scope("shrinking-external")
        val book = File(root, scope).apply { mkdirs() }
        val external = File(root, "external").apply { mkdirs() }
        val other = File(external, "${"c".repeat(64)}.wav").apply { writeBytes(ByteArray(60)) }
        val first = audio(book, 'a', 40, 1000)
        val second = audio(book, 'b', 40, 2000)
        val ownerA = "shared-shrink-a-${root.name}"
        val ownerB = "shared-shrink-b-${root.name}"
        NativeNarrationCache.retain(root, ownerA, scope, setOf(first.name))
        NativeNarrationCache.retain(root, ownerB, scope, setOf(second.name))
        try {
            assertTrue(NativeNarrationCache.prune(root, 100, externalRoot = external).isEmpty())
            assertTrue(other.delete())
            NativeNarrationCache.retain(root, ownerA, scope, emptySet())
            assertTrue(first.isFile)
            assertTrue(second.isFile)
            assertEquals(80L, NativeNarrationCache.usage(root).totalBytes)
        } finally {
            NativeNarrationCache.retain(root, ownerA, scope, emptySet())
            NativeNarrationCache.retain(root, ownerB, scope, emptySet())
        }
    }

    @Test fun deferredSharedBudgetRecountsNewExternalAudioAndTimingBytes() = withCache { root ->
        val scope = NativeNarrationCache.scope("growing-external")
        val book = File(root, scope).apply { mkdirs() }
        val external = File(root, "external").apply { mkdirs() }
        val other = File(external, "${"c".repeat(64)}.wav").apply { writeBytes(ByteArray(20)) }
        val first = audio(book, 'a', 60, 1000)
        val second = audio(book, 'b', 60, 2000)
        val ownerA = "shared-grow-a-${root.name}"
        val ownerB = "shared-grow-b-${root.name}"
        NativeNarrationCache.retain(root, ownerA, scope, setOf(first.name))
        NativeNarrationCache.retain(root, ownerB, scope, setOf(second.name))
        try {
            assertTrue(NativeNarrationCache.prune(root, 100, externalRoot = external).isEmpty())
            val timing = File(external, "${other.name}.timing").apply { writeBytes(ByteArray(60)) }
            NativeNarrationCache.retain(root, ownerA, scope, emptySet())
            assertFalse(first.exists())
            assertTrue(second.isFile)
            NativeNarrationCache.retain(root, ownerB, scope, emptySet())
            assertFalse(second.exists())
            assertTrue(other.isFile)
            assertTrue(timing.isFile)
            assertTrue(NativeNarrationCache.usage(root).totalBytes + NativeNarrationCache.dartBytes(external) <= 100)
        } finally {
            NativeNarrationCache.retain(root, ownerA, scope, emptySet())
            NativeNarrationCache.retain(root, ownerB, scope, emptySet())
        }
    }

    @Test fun streamReleaseAlsoRefreshesTheSharedBudget() = withCache { root ->
        val scope = NativeNarrationCache.scope("stream-external")
        val book = File(root, scope).apply { mkdirs() }
        val external = File(root, "external").apply { mkdirs() }
        val other = File(external, "${"c".repeat(64)}.wav").apply { writeBytes(ByteArray(80)) }
        val audio = audio(book, 'a', 40, 1000)
        val spool = NativeNarrationCache.createStream(root, scope).apply { writeBytes(ByteArray(40)) }
        val owner = "shared-spool-${root.name}"
        NativeNarrationCache.retain(root, owner, scope, setOf(audio.name))
        try {
            NativeNarrationCache.prune(root, 100, externalRoot = external)
            assertTrue(audio.isFile)
            assertTrue(spool.isFile)
            other.writeBytes(ByteArray(20))
            NativeNarrationCache.releaseStream(spool)
            assertFalse(spool.exists())
            NativeNarrationCache.retain(root, owner, scope, emptySet())
            assertTrue(audio.isFile)
            assertTrue(other.isFile)
            assertEquals(40L, NativeNarrationCache.usage(root).totalBytes)
        } finally {
            NativeNarrationCache.releaseStream(spool)
            NativeNarrationCache.retain(root, owner, scope, emptySet())
        }
    }

    @Test fun convergedBudgetDoesNotRescanOnLaterStreamReleases() = withCache { directory ->
        val root = object : File(directory.path) {
            var scans = 0
            override fun listFiles(): Array<File>? { scans++; return super.listFiles() }
        }
        val scope = NativeNarrationCache.scope("settled-budget")
        val book = File(root, scope).apply { mkdirs() }
        val first = audio(book, 'a', 60, 1000)
        val second = audio(book, 'b', 60, 2000)
        val stream = NativeNarrationCache.createStream(root, scope)
        val ownerA = "settled-a-${root.name}"
        val ownerB = "settled-b-${root.name}"
        NativeNarrationCache.retain(root, ownerA, scope, setOf(first.name))
        NativeNarrationCache.retain(root, ownerB, scope, setOf(second.name))
        try {
            assertTrue(NativeNarrationCache.prune(root, 100).isEmpty())
            NativeNarrationCache.retain(root, ownerA, scope, emptySet())
            assertFalse(first.exists())
            assertTrue(second.isFile)
            val scans = root.scans
            NativeNarrationCache.releaseStream(stream)
            assertEquals(scans, root.scans)
            assertTrue(second.isFile)
        } finally {
            NativeNarrationCache.releaseStream(stream)
            NativeNarrationCache.retain(root, ownerA, scope, emptySet())
            NativeNarrationCache.retain(root, ownerB, scope, emptySet())
        }
    }

    @Test fun concurrentLeaseReleasesConvergeWithoutAnotherPruneCall() = withCache { root ->
        val scope = NativeNarrationCache.scope("concurrent-budget")
        val book = File(root, scope).apply { mkdirs() }
        val files = ('a'..'f').mapIndexed { index, name -> audio(book, name, 30, 1000L + index) }
        val owners = files.indices.map { "concurrent-${root.name}-$it" }
        for (index in files.indices) NativeNarrationCache.retain(root, owners[index], scope, setOf(files[index].name))
        try {
            assertTrue(NativeNarrationCache.prune(root, 100).isEmpty())
            assertEquals(180L, NativeNarrationCache.usage(root).totalBytes)
            val start = java.util.concurrent.CountDownLatch(1)
            val failure = java.util.concurrent.atomic.AtomicReference<Throwable>()
            val workers = owners.dropLast(1).map { owner ->
                Thread {
                    try {
                        check(start.await(5, java.util.concurrent.TimeUnit.SECONDS))
                        NativeNarrationCache.retain(root, owner, scope, emptySet())
                    } catch (error: Throwable) { failure.compareAndSet(null, error) }
                }.apply { start() }
            }
            start.countDown()
            workers.forEach { it.join(5000); assertFalse(it.isAlive) }
            failure.get()?.let { throw AssertionError("release failed", it) }
            val settled = NativeNarrationCache.usage(root)
            assertTrue(settled.totalBytes <= 100L)
            assertEquals(30L, settled.pinnedBytes)
            assertTrue(files.last().isFile)
        } finally {
            owners.forEach { NativeNarrationCache.retain(root, it, scope, emptySet()) }
        }
    }

    @Test fun sharedAudioSurvivesUntilBothOwnersReleaseThenHonorsTheRememberedBudget() = withCache { root ->
        val scope = NativeNarrationCache.scope("shared-budget")
        val book = File(root, scope).apply { mkdirs() }
        val shared = audio(book, 'a', 40, 1000)
        val current = audio(book, 'b', 40, 2000)
        val first = "shared-a-${root.name}"
        val second = "shared-b-${root.name}"
        val active = "shared-current-${root.name}"
        NativeNarrationCache.retain(root, first, scope, setOf(shared.name))
        NativeNarrationCache.retain(root, second, scope, setOf(shared.name))
        NativeNarrationCache.retain(root, active, scope, setOf(current.name))
        try {
            assertTrue(NativeNarrationCache.prune(root, 30).isEmpty())
            NativeNarrationCache.retain(root, first, scope, emptySet())
            assertTrue(shared.isFile)
            NativeNarrationCache.retain(root, second, scope, emptySet())
            assertFalse(shared.exists())
            assertTrue(current.isFile)
            assertEquals(40L, NativeNarrationCache.usage(root).pinnedBytes)
            NativeNarrationCache.retain(root, active, scope, emptySet())
            assertEquals(0L, NativeNarrationCache.usage(root).totalBytes)
        } finally {
            for (owner in listOf(first, second, active)) NativeNarrationCache.retain(root, owner, scope, emptySet())
        }
    }

    @Test fun clearRetiresAnActiveSpoolUntilItsFinalReleaseWithoutAPriorBudgetScan() = withCache { root ->
        val scope = NativeNarrationCache.scope("clear-spool-release")
        val otherScope = NativeNarrationCache.scope("other-spool-release")
        val stream = NativeNarrationCache.createStream(root, scope).apply { writeBytes(ByteArray(30)) }
        val other = NativeNarrationCache.createStream(root, otherScope).apply { writeBytes(ByteArray(20)) }
        try {
            assertEquals(1, NativeNarrationCache.clearBook(root, scope).deferredFiles)
            assertTrue(stream.isFile)
            assertTrue(other.isFile)
            NativeNarrationCache.releaseStream(stream)
            assertFalse(stream.exists())
            assertTrue(other.isFile)
            assertEquals(20L, NativeNarrationCache.usage(root).pinnedBytes)
        } finally {
            NativeNarrationCache.releaseStream(stream)
            NativeNarrationCache.releaseStream(other)
        }
    }

    @Test fun clearDuringSynthesisRetiresTheFutureFileUntilTheLastLease() = withCache { root ->
        val scope = NativeNarrationCache.scope("late")
        val key = "a".repeat(64)
        val temp = NativeNarrationCache.createStream(root, scope)
        try {
            NativeNarrationCache.retain(root, "late-a", scope, setOf(key))
            NativeNarrationCache.retain(root, "late-b", scope, setOf(key))
            assertEquals(1, NativeNarrationCache.clearBook(root, scope).deferredFiles)
            val file = audio(File(root, scope), 'a', 100, 1000)
            NativeNarrationCache.retain(root, "late-a", scope, emptySet())
            assertTrue(file.exists())
            NativeNarrationCache.retain(root, "late-b", scope, emptySet())
            assertFalse(file.exists())
            assertTrue(temp.exists())
        } finally {
            NativeNarrationCache.releaseStream(temp)
            NativeNarrationCache.retain(root, "late-a", scope, emptySet())
            NativeNarrationCache.retain(root, "late-b", scope, emptySet())
        }
    }

    @Test fun aRealDeletionFailureIsReportedAndNeverPretendsTheBookWasCleared() = withCache { root ->
        val scope = NativeNarrationCache.scope("blocked")
        val directory = File(root, scope).apply { mkdirs() }
        val blocked = audio(directory, 'a', 10, 1000)
        assertThrows(java.io.IOException::class.java) { NativeNarrationCache.clearBook(root, scope) { false } }
        assertTrue(blocked.isFile)
        assertEquals(10L, NativeNarrationCache.usage(root, scope).bookBytes)
    }

    @Test fun timingDeletionFailureAlsoReachesTheCaller() = withCache { root ->
        val scope = NativeNarrationCache.scope("timing")
        val directory = File(root, scope).apply { mkdirs() }
        val file = audio(directory, 'b', 10, 1000)
        val timing = File(directory, "${file.name}.timing").apply { writeText("timing") }
        assertThrows(java.io.IOException::class.java) {
            NativeNarrationCache.clearBook(root, scope) { if (it == timing) false else it.delete() }
        }
        assertTrue(timing.exists())
        assertFalse(file.exists())
    }
    @Test fun bookUsageAndClearKeepTheOtherBookAndDeferActiveAudio() = withCache { root ->
        val scopeA = NativeNarrationCache.scope("book-a")
        val scopeB = NativeNarrationCache.scope("book-b")
        val a = File(root, scopeA).apply { mkdirs() }
        val b = File(root, scopeB).apply { mkdirs() }
        val active = audio(a, 'a', 10, 1000)
        val unused = audio(a, 'b', 20, 2000)
        val other = audio(b, 'c', 30, 3000)
        NativeNarrationCache.retain(root, "test-owner", scopeA, setOf(active.name))
        try {
            val usage = NativeNarrationCache.usage(root, scopeA)
            assertEquals(60L, usage.totalBytes)
            assertEquals(30L, usage.bookBytes)
            assertEquals(10L, usage.pinnedBytes)
            val clear = NativeNarrationCache.clearBook(root, scopeA)
            assertEquals(1, clear.removedFiles)
            assertEquals(20L, clear.removedBytes)
            assertEquals(1, clear.deferredFiles)
            assertTrue(active.exists()); assertFalse(unused.exists()); assertTrue(other.exists())
        } finally { NativeNarrationCache.retain(root, "test-owner", scopeA, emptySet()) }
        assertFalse(active.exists())
        assertTrue(other.exists())
    }

    @Test fun legacyCurrentAudioIsClaimedBeforeTheBudgetCanEvictIt() = withCache { root ->
        val legacy = audio(root, 'a', 10, 1000)
        val scope = NativeNarrationCache.scope("book")
        NativeNarrationCache.retain(root, "legacy-owner", scope, setOf(legacy.name))
        try {
            assertFalse(legacy.exists())
            assertTrue(File(root, "$scope/${legacy.name}").exists())
            assertTrue(NativeNarrationCache.prune(root, 0).isEmpty())
        } finally { NativeNarrationCache.retain(root, "legacy-owner", scope, emptySet()) }
    }

    @Test fun theOtherCacheIsOnlyCountedAndIncludesItsTimingBytes() = withCache { root ->
        val book = File(root, NativeNarrationCache.scope("dart")).apply { mkdirs() }
        val file = File(book, "${"a".repeat(64)}.wav").apply { writeBytes(ByteArray(10)) }
        val timing = File(book, "${file.name}.timing").apply { writeBytes(ByteArray(5)) }
        val unrelated = File(book, "music.mp3").apply { writeBytes(ByteArray(99)) }
        val nested = File(root, "other").apply { mkdirs() }
        File(nested, "${"b".repeat(64)}.mp3").writeBytes(ByteArray(99))
        assertEquals(15L, NativeNarrationCache.dartBytes(root))
        assertTrue(file.isFile); assertTrue(timing.isFile); assertTrue(unrelated.isFile)
    }

    @Test fun theSharedBudgetCountsFlatAndBookScopedOpusIncludingRetries() = withCache { root ->
        val book = File(root, NativeNarrationCache.scope("opus")).apply { mkdirs() }
        val flat = File(root, "${"a".repeat(64)}.opus").apply { writeBytes(ByteArray(10)) }
        val retry = File(book, "${"b".repeat(64)}.retry-123-1.opus").apply { writeBytes(ByteArray(20)) }
        val timing = File(book, "${retry.name}.timing").apply { writeBytes(ByteArray(5)) }
        val unrelated = File(book, "music.opus").apply { writeBytes(ByteArray(99)) }
        assertEquals(35L, NativeNarrationCache.dartBytes(root))
        for (file in listOf(flat, retry, timing, unrelated)) assertTrue(file.isFile)
    }

    @Test fun growingWavUsageIsBookScopedAndClearDefersEveryActiveSpool() = withCache { root ->
        val scopeA = NativeNarrationCache.scope("growing-a")
        val scopeB = NativeNarrationCache.scope("growing-b")
        val a = File(root, scopeA).apply { mkdirs() }
        val first = NativeNarrationCache.createStream(root, scopeA).apply { writeBytes(ByteArray(10)) }
        val other = NativeNarrationCache.createStream(root, scopeB).apply { writeBytes(ByteArray(20)) }
        try {
            val complete = audio(a, 'a', 15, 1000)
            val unrelated = File(a, "download.part").apply { writeBytes(ByteArray(99)) }
            val usage = NativeNarrationCache.usage(root, scopeA)
            assertEquals(45L, usage.totalBytes)
            assertEquals(25L, usage.bookBytes)
            assertEquals(30L, usage.pinnedBytes)
            assertEquals(3, usage.files)
            assertEquals(2, usage.bookFiles)
            first.appendBytes(ByteArray(5))
            assertEquals(50L, NativeNarrationCache.usage(root, scopeA).totalBytes)
            assertEquals(30L, NativeNarrationCache.usage(root, scopeA).bookBytes)
            val clear = NativeNarrationCache.clearBook(root, scopeA)
            assertEquals(1, clear.removedFiles)
            assertEquals(15L, clear.removedBytes)
            assertEquals(1, clear.deferredFiles)
            assertFalse(complete.exists())
            assertTrue(NativeNarrationCache.prune(root, 0).isEmpty())
            for (file in listOf(first, other, unrelated)) assertTrue(file.isFile)
            // The producer releases its spool. The other book remains protected.
            first.delete()
            NativeNarrationCache.releaseStream(first)
            assertEquals(0L, NativeNarrationCache.usage(root, scopeA).bookBytes)
            assertEquals(20L, NativeNarrationCache.usage(root).pinnedBytes)
        } finally {
            NativeNarrationCache.releaseStream(first)
            NativeNarrationCache.releaseStream(other)
        }
    }

    @Test fun growingWavConsumesTheBudgetExactlyOnceAndIsNeverEvicted() = withCache { root ->
        val scope = NativeNarrationCache.scope("budget")
        val book = File(root, scope).apply { mkdirs() }
        val stream = NativeNarrationCache.createStream(root, scope).apply { writeBytes(ByteArray(30)) }
        try {
            val oldest = audio(book, 'a', 40, 1000)
            val recent = audio(book, 'b', 20, 2000)
            assertEquals(90L, NativeNarrationCache.usage(root, scope).bookBytes)
            assertEquals(setOf("$scope/${oldest.name}"), NativeNarrationCache.prune(root, 60))
            assertTrue(stream.isFile)
            assertTrue(recent.isFile)
            assertEquals(50L, NativeNarrationCache.usage(root, scope).bookBytes)
            assertEquals(setOf("$scope/${recent.name}"), NativeNarrationCache.prune(root, 0))
            assertTrue(stream.isFile)
            assertEquals(30L, NativeNarrationCache.usage(root, scope).pinnedBytes)
        } finally { NativeNarrationCache.releaseStream(stream) }
    }

    @Test fun startingAnotherBookCleansOrphansWithoutTouchingItsActiveSpool() = withCache { root ->
        val scopeA = NativeNarrationCache.scope("abandoned")
        val scopeB = NativeNarrationCache.scope("current")
        val a = File(root, scopeA).apply { mkdirs() }
        val orphan = File(a, "stream-old-process.part").apply { writeBytes(ByteArray(30)) }
        val complete = audio(a, 'a', 10, 1000)
        val unrelated = File(a, "download.part").apply { writeText("keep") }
        val active = NativeNarrationCache.createStream(root, scopeB).apply { writeBytes(ByteArray(20)) }
        try {
            assertEquals(20L, NativeNarrationCache.usage(root).pinnedBytes)
            NativeNarrationCache.cleanupOrphanStreams(root)
            assertFalse(orphan.exists())
            assertTrue(complete.isFile)
            assertEquals("keep", unrelated.readText())
            active.appendBytes(ByteArray(5))
            assertEquals(25L, active.length())
            assertEquals(35L, NativeNarrationCache.usage(root).totalBytes)
        } finally { NativeNarrationCache.releaseStream(active) }
    }

    @Test fun clearBookRemovesOrphansWithoutStartingTheBookAgain() = withCache { root ->
        val scope = NativeNarrationCache.scope("clear-orphan")
        val book = File(root, scope).apply { mkdirs() }
        val orphan = File(book, "stream-abandoned.part").apply { writeBytes(ByteArray(30)) }
        val active = NativeNarrationCache.createStream(root, scope).apply { writeBytes(ByteArray(10)) }
        try {
            val clear = NativeNarrationCache.clearBook(root, scope)
            assertEquals(1, clear.removedFiles)
            assertEquals(30L, clear.removedBytes)
            assertEquals(1, clear.deferredFiles)
            assertFalse(orphan.exists())
            assertTrue(active.isFile)
            assertEquals(10L, NativeNarrationCache.usage(root, scope).bookBytes)
        } finally { NativeNarrationCache.releaseStream(active) }
    }

    @Test fun maintenanceReclaimsReleasedAndAbandonedSpoolsEvenBelowBudget() = withCache { root ->
        val scope = NativeNarrationCache.scope("prune-orphan")
        val book = File(root, scope).apply { mkdirs() }
        val abandoned = File(book, "stream-abandoned.part").apply { writeBytes(ByteArray(30)) }
        val released = NativeNarrationCache.createStream(root, scope).apply { writeBytes(ByteArray(20)) }
        NativeNarrationCache.releaseStream(released)
        val complete = audio(book, 'a', 10, 1000)
        assertEquals(0L, NativeNarrationCache.usage(root).pinnedBytes)
        assertEquals(setOf("$scope/${abandoned.name}", "$scope/${released.name}"),
            NativeNarrationCache.prune(root, 1000))
        assertFalse(abandoned.exists())
        assertFalse(released.exists())
        assertTrue(complete.isFile)
        assertEquals(10L, NativeNarrationCache.usage(root).totalBytes)
    }

    @Test fun workerCreatedSpoolIsProtectedBeforePlatformThreadPublication() = withCache { root ->
        val scope = NativeNarrationCache.scope("worker")
        val created = java.util.concurrent.CountDownLatch(1)
        val maintained = java.util.concurrent.CountDownLatch(1)
        val file = java.util.concurrent.atomic.AtomicReference<File>()
        val failure = java.util.concurrent.atomic.AtomicReference<Throwable>()
        val worker = Thread {
            try {
                val stream = NativeNarrationCache.createStream(root, scope)
                file.set(stream)
                stream.writeBytes(ByteArray(10))
                created.countDown()
                check(maintained.await(5, java.util.concurrent.TimeUnit.SECONDS))
                java.io.RandomAccessFile(stream, "rw").use { output ->
                    check(output.length() == 10L)
                    output.seek(output.length())
                    output.write(ByteArray(5))
                }
            } catch (error: Throwable) { failure.set(error); created.countDown() }
        }.apply { start() }
        try {
            assertTrue(created.await(5, java.util.concurrent.TimeUnit.SECONDS))
            NativeNarrationCache.cleanupOrphanStreams(root)
            assertTrue(NativeNarrationCache.prune(root, 0).isEmpty())
            assertEquals(1, NativeNarrationCache.clearBook(root, scope).deferredFiles)
            maintained.countDown()
            worker.join(5000)
            assertFalse(worker.isAlive)
            failure.get()?.let { throw AssertionError("worker failed", it) }
            assertEquals(15L, file.get().length())
        } finally {
            maintained.countDown()
            worker.join(5000)
            file.get()?.let { NativeNarrationCache.releaseStream(it) }
        }
    }
    private fun withCache(action: (File) -> Unit) {
        val root = Files.createTempDirectory("native-cache-").toFile()
        try { action(root) } finally { root.deleteRecursively() }
    }

    private fun audio(root: File, name: Char, bytes: Int, time: Long) =
        File(root, name.toString().repeat(64)).apply { writeBytes(ByteArray(bytes)); setLastModified(time) }

    @Test fun timingBytesCountAndPinnedAudioSurvivesOverBudget() = withCache { root ->
        val oldest = audio(root, 'a', 10, 1000)
        File(root, "${oldest.name}.timing").writeBytes(ByteArray(10))
        val pinned = audio(root, 'b', 30, 2000)
        val recent = audio(root, 'c', 5, 3000)
        assertEquals(setOf(oldest.name, recent.name), NativeNarrationCache.prune(root, 20, setOf(pinned.name)))
        assertTrue(pinned.isFile)
        assertFalse(File(root, "${oldest.name}.timing").exists())
        assertEquals(setOf(pinned.name), NativeNarrationCache.prune(root, 20, emptySet()))
    }

    @Test fun budgetUsesTheConfiguredSizeInsteadOfAFixedFortyMiB() = withCache { root ->
        val file = audio(root, 'a', 30, 1000)
        assertTrue(NativeNarrationCache.prune(root, 30, emptySet()).isEmpty())
        assertTrue(file.exists())
        assertEquals(setOf(file.name), NativeNarrationCache.prune(root, 29, emptySet()))
    }

    @Test fun unrelatedFilesDirectoriesAndTemporaryFilesRemainUntouched() = withCache { root ->
        val unrelated = File(root, "music.mp3").apply { writeBytes(ByteArray(100)) }
        val timing = File(root, "music.mp3.timing").apply { writeText("keep") }
        val staged = File(root, "session.part").apply { writeBytes(ByteArray(100)) }
        val directory = File(root, "d".repeat(64)).apply { mkdirs() }
        val nested = File(directory, "a".repeat(64)).apply { writeText("keep") }
        val controlled = audio(root, 'e', 1, 1000)
        val orphan = File(root, "${"f".repeat(64)}.timing").apply { writeText("orphan") }
        assertEquals(setOf(controlled.name), NativeNarrationCache.prune(root, 0, emptySet()))
        for (file in listOf(unrelated, timing, staged, nested)) assertTrue(file.isFile)
        assertFalse(orphan.exists())
    }
}
