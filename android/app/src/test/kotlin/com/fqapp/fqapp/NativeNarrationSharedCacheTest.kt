package com.fqapp.fqapp

import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationSharedCacheTest {
    @Test fun workerReleasesOnlyTheDirectoryUsedBeforeDetach() = withCache { root, external ->
        val unused = NativeNarrationCacheTasks.Client()
        unused.closed = true
        unused.release()
        val client = NativeNarrationCacheTasks.Client()
        val clip = dartAudio(external, 'a', 40, 1000)
        val owner = client.owner(root, "dart")
        NativeNarrationCache.beginDart(root, external, owner, 1, setOf(clip.path), 0)
        NativeNarrationCache.endDart(root, external, owner, 1, setOf(clip.path), 0)
        assertTrue(clip.exists())
        client.closed = true
        client.release()
        assertFalse(clip.exists())
        assertThrows(IllegalStateException::class.java) { client.owner(root, "late") }
    }

    @Test fun dartTransactionProtectsCompleteAudioAndTemporaryWritesUntilEnd() = withCache { root, external ->
        val owner = "transaction-${root.name}/dart"
        val clip = dartAudio(external, 'a', 40, 1000)
        val temporary = File(external, "${clip.name}.123-1.tmp").apply { writeText("writing") }
        NativeNarrationCache.beginDart(root, external, owner, 1, emptySet(), 0)
        try {
            NativeNarrationCache.prune(root, 0, externalRoot = external)
            assertTrue(clip.isFile)
            assertTrue(temporary.isFile)
            NativeNarrationCache.endDart(root, external, owner, 1, setOf(clip.path), 0)
            assertTrue(clip.isFile)
            assertFalse(temporary.exists())
            NativeNarrationCache.beginDart(root, external, owner, 2, emptySet(), 0)
            NativeNarrationCache.endDart(root, external, owner, 2, emptySet(), 0)
            assertFalse(clip.exists())
        } finally { NativeNarrationCache.releaseDartClient(root, owner.substringBefore('/')) }
    }

    @Test fun publicationAndConcurrentMaintenanceConvergeAcrossBothTrees() = withCache { root, external ->
        val scope = NativeNarrationCache.scope("shared-publish")
        val native = nativeAudio(File(root, scope).apply { mkdirs() }, 'b', 60, 2000)
        val clip = dartAudio(external, 'a', 60, 1000)
        val owner = "publication-${root.name}/dart"
        NativeNarrationCache.retain(root, "native-${root.name}", scope, setOf(native.name))
        NativeNarrationCache.beginDart(root, external, owner, 1, emptySet(), 100)
        try {
            assertTrue(NativeNarrationCache.prune(root, 100, externalRoot = external).isEmpty())
            NativeNarrationCache.endDart(root, external, owner, 1, setOf(clip.path), 100)
            assertEquals(120L, NativeNarrationCache.usage(root).totalBytes + NativeNarrationCache.dartBytes(external))
            val start = CountDownLatch(1)
            val failure = AtomicReference<Throwable>()
            val workers = listOf(
                Thread {
                    try {
                        check(start.await(5, TimeUnit.SECONDS))
                        NativeNarrationCache.beginDart(root, external, owner, 2, emptySet(), 100)
                        NativeNarrationCache.endDart(root, external, owner, 2, emptySet(), 100)
                    } catch (error: Throwable) { failure.compareAndSet(null, error) }
                },
                Thread {
                    try {
                        check(start.await(5, TimeUnit.SECONDS))
                        NativeNarrationCache.prune(root, 100, externalRoot = external)
                    } catch (error: Throwable) { failure.compareAndSet(null, error) }
                },
            ).onEach { it.start() }
            start.countDown()
            workers.forEach { it.join(5000); assertFalse(it.isAlive) }
            failure.get()?.let { throw AssertionError("shared maintenance failed", it) }
            assertTrue(native.isFile)
            assertFalse(clip.exists())
            assertTrue(NativeNarrationCache.usage(root).totalBytes + NativeNarrationCache.dartBytes(external) <= 100L)
        } finally {
            NativeNarrationCache.retain(root, "native-${root.name}", scope, emptySet())
            NativeNarrationCache.releaseDartClient(root, owner.substringBefore('/'))
        }
    }

    @Test fun aSharedDartClipSurvivesUntilEveryClientReleasesItsLease() = withCache { root, external ->
        val clip = dartAudio(external, 'a', 40, 1000)
        val first = "first-${root.name}/dart"
        val second = "second-${root.name}/dart"
        try {
            for (owner in listOf(first, second)) {
                NativeNarrationCache.beginDart(root, external, owner, 1, setOf(clip.path), 0)
                NativeNarrationCache.endDart(root, external, owner, 1, setOf(clip.path), 0)
            }
            NativeNarrationCache.beginDart(root, external, first, 2, emptySet(), 0)
            NativeNarrationCache.endDart(root, external, first, 2, emptySet(), 0)
            assertTrue(clip.isFile)
            NativeNarrationCache.beginDart(root, external, second, 2, emptySet(), 0)
            NativeNarrationCache.endDart(root, external, second, 2, emptySet(), 0)
            assertFalse(clip.exists())
        } finally {
            NativeNarrationCache.releaseDartClient(root, first.substringBefore('/'))
            NativeNarrationCache.releaseDartClient(root, second.substringBefore('/'))
        }
    }

    @Test fun staleEndCannotOverwriteNewerPinsAndDuplicateEndIsSafe() = withCache { root, external ->
        val clip = dartAudio(external, 'a', 40, 1000)
        val owner = "stale-${root.name}/dart"
        try {
            NativeNarrationCache.beginDart(root, external, owner, 1, emptySet(), 0)
            NativeNarrationCache.beginDart(root, external, owner, 2, setOf(clip.path), 0)
            NativeNarrationCache.endDart(root, external, owner, 2, setOf(clip.path), 0)
            NativeNarrationCache.endDart(root, external, owner, 1, emptySet(), 0)
            NativeNarrationCache.endDart(root, external, owner, 1, emptySet(), 0)
            assertTrue(clip.isFile)
            NativeNarrationCache.beginDart(root, external, owner, 3, emptySet(), 0)
            NativeNarrationCache.endDart(root, external, owner, 3, emptySet(), 0)
            assertFalse(clip.exists())
        } finally { NativeNarrationCache.releaseDartClient(root, owner.substringBefore('/')) }
    }

    @Test fun detachReleasesAbandonedOperationsWithoutReleasingAnotherClient() = withCache { root, external ->
        val abandoned = dartAudio(external, 'a', 40, 1000)
        val playing = dartAudio(external, 'b', 40, 2000)
        val first = "detached-${root.name}/dart"
        val second = "playing-${root.name}/dart"
        try {
            NativeNarrationCache.beginDart(root, external, first, 1, setOf(abandoned.path), 0)
            NativeNarrationCache.beginDart(root, external, second, 1, setOf(playing.path), 0)
            NativeNarrationCache.endDart(root, external, second, 1, setOf(playing.path), 0)
            NativeNarrationCache.releaseDartClient(root, first.substringBefore('/'))
            assertFalse(abandoned.exists())
            assertTrue(playing.isFile)
            NativeNarrationCache.releaseDartClient(root, second.substringBefore('/'))
            assertFalse(playing.exists())
        } finally {
            NativeNarrationCache.releaseDartClient(root, first.substringBefore('/'))
            NativeNarrationCache.releaseDartClient(root, second.substringBefore('/'))
        }
    }

    @Test fun nativeDecoderAndGrowingStreamRemainProtectedDuringSharedEviction() = withCache { root, external ->
        val scope = NativeNarrationCache.scope("native-leases")
        val native = nativeAudio(File(root, scope).apply { mkdirs() }, 'a', 30, 1000)
        val stream = NativeNarrationCache.createStream(root, scope).apply { writeBytes(ByteArray(20)) }
        val owner = "decoder-${root.name}"
        NativeNarrationCache.retain(root, owner, scope, setOf(native.name))
        try {
            dartAudio(external, 'b', 50, 2000)
            NativeNarrationCache.configureShared(root, external, 0)
            NativeNarrationCache.prune(root, 999, externalRoot = external)
            assertTrue(native.isFile)
            assertTrue(stream.isFile)
            assertEquals(50L, NativeNarrationCache.usage(root).pinnedBytes)
            assertEquals(0L, NativeNarrationCache.dartBytes(external))
        } finally {
            NativeNarrationCache.retain(root, owner, scope, emptySet())
            NativeNarrationCache.releaseStream(stream)
        }
        assertEquals(0L, NativeNarrationCache.usage(root).totalBytes)
    }

    @Test fun recoveredCapacityAndExplicitCapacityChangesOverrideStaleManifestBudgets() = withCache { root, external ->
        File(root, ".shared-capacity-v1").writeText("100")
        val native = nativeAudio(root, 'a', 60, 1000)
        val clip = dartAudio(external, 'b', 40, 2000)
        NativeNarrationCache.prune(root, 0, externalRoot = external)
        assertTrue(native.isFile)
        assertTrue(clip.isFile)
        NativeNarrationCache.configureShared(root, external, 150)
        val recent = dartAudio(external, 'c', 50, 3000)
        NativeNarrationCache.prune(root, 100, externalRoot = external)
        assertTrue(native.isFile)
        assertTrue(clip.isFile)
        assertTrue(recent.isFile)
        NativeNarrationCache.configureShared(root, external, 50)
        NativeNarrationCache.prune(root, 150, externalRoot = external)
        assertFalse(native.exists())
        assertFalse(clip.exists())
        assertTrue(recent.isFile)
        assertEquals("50", File(root, ".shared-capacity-v1").readText())
    }

    @Test fun sharedEvictionIncludesTimingAndNeverTouchesUnrelatedFiles() = withCache { root, external ->
        val book = File(external, NativeNarrationCache.scope("timing")).apply { mkdirs() }
        val clip = dartAudio(book, 'a', 20, 1000)
        val timing = File(book, "${clip.name}.timing").apply { writeBytes(ByteArray(30)) }
        val orphan = File(book, "${"b".repeat(64)}.wav.timing").apply { writeText("abandoned") }
        val temporary = File(book, "${"c".repeat(64)}.wav.timing.12.tmp").apply { writeText("abandoned") }
        val unrelated = File(book, "music.mp3").apply { writeText("keep") }
        val unrelatedTiming = File(book, "music.mp3.timing").apply { writeText("keep") }
        val nested = File(external, "other").apply { mkdirs() }
        val outside = dartAudio(nested, 'd', 99, 1000)
        NativeNarrationCache.configureShared(root, external, 49)
        NativeNarrationCache.prune(root, 999, externalRoot = external)
        for (file in listOf(clip, timing, orphan, temporary)) assertFalse(file.exists())
        for (file in listOf(unrelated, unrelatedTiming, outside)) assertTrue(file.isFile)
        assertEquals(0L, NativeNarrationCache.dartBytes(external))
    }

    @Test fun failedDeletionRetainsItsBytesAndLaterMaintenanceCanRetry() = withCache { root, external ->
        val clip = dartAudio(external, 'a', 20, 1000)
        val timing = File(external, "${clip.name}.timing").apply { writeBytes(ByteArray(30)) }
        NativeNarrationCache.configureShared(root, external, 0)
        NativeNarrationCache.prune(root, 0, externalRoot = external, remove = { false })
        assertTrue(clip.isFile)
        assertEquals(50L, NativeNarrationCache.dartBytes(external))
        NativeNarrationCache.prune(root, 0, externalRoot = external,
            remove = { file -> file != timing && file.delete() })
        assertFalse(clip.exists())
        assertTrue(timing.isFile)
        assertEquals(30L, NativeNarrationCache.dartBytes(external))
        NativeNarrationCache.prune(root, 0, externalRoot = external)
        assertFalse(timing.exists())
        assertEquals(0L, NativeNarrationCache.dartBytes(external))
    }

    @Test fun invalidPinPathsFailBeforeTheyCanProtectUnrelatedFiles() = withCache { root, external ->
        val unrelated = File(external, "music.mp3").apply { writeText("keep") }
        assertThrows(IllegalArgumentException::class.java) {
            NativeNarrationCache.beginDart(root, external, "invalid-${root.name}/dart", 1, setOf(unrelated.path), 0)
        }
        assertEquals("keep", unrelated.readText())
    }

    private fun withCache(action: (File, File) -> Unit) {
        val directory = Files.createTempDirectory("native-shared-cache-").toFile()
        val root = File(directory, "native").apply { mkdirs() }
        val external = File(directory, "dart").apply { mkdirs() }
        try { action(root, external) } finally { directory.deleteRecursively() }
    }

    private fun nativeAudio(root: File, name: Char, bytes: Int, time: Long) =
        File(root, name.toString().repeat(64)).apply { writeBytes(ByteArray(bytes)); setLastModified(time) }

    private fun dartAudio(root: File, name: Char, bytes: Int, time: Long) =
        File(root, "${name.toString().repeat(64)}.wav").apply { writeBytes(ByteArray(bytes)); setLastModified(time) }
}
