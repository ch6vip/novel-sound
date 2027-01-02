package com.fqapp.fqapp

import io.flutter.plugin.common.BinaryMessenger
import java.io.File
import java.io.IOException
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.*
import org.junit.Test

class ReadAloudPcmBridgeTest {
    @Test fun encodedSessionsWaitForDetectedFramesAndKeepPcmCapabilitiesSeparate() = withBridge { bridge, root, _ ->
        val path = checkNotNull(await<String?> { bridge.openEncoded("encoded", it) })
        val data = byteArrayOf(0xff.toByte(), 0xfb.toByte(), 0x54, 0) + ByteArray(188)
        val first = await<Triple<Boolean, Boolean, String?>> { callback ->
            bridge.appendEncoded(path, data) { accepted, ready, mime -> callback(Triple(accepted, ready, mime)) }
        }
        assertTrue(first.first); assertFalse(first.second); assertEquals("audio/mpeg", first.third)
        val second = await<Triple<Boolean, Boolean, String?>> { callback ->
            bridge.appendEncoded(path, data) { accepted, ready, mime -> callback(Triple(accepted, ready, mime)) }
        }
        assertTrue(second.first); assertTrue(second.second)
        assertFalse(await<Boolean> { bridge.append(path, byteArrayOf(1, 2), it) })
        assertTrue(await<Boolean> { bridge.end(path, true, it) })
        assertTrue(await<Boolean> { bridge.release(path, it) })
        assertFalse(File(path).exists()); assertEquals(0L, NativeNarrationCache.usage(root).pinnedBytes)
        val invalid = checkNotNull(await<String?> { bridge.openEncoded("unsupported", it) })
        val result = await<Boolean> { callback ->
            bridge.appendEncoded(invalid, "0000ftypisom".toByteArray()) { accepted, _, _ -> callback(accepted) }
        }
        assertFalse(result); assertFalse(checkNotNull(bridge.stream(invalid)).hasAudio)
    }

    private fun <T> await(register: ((T) -> Unit) -> Unit): T {
        val done = CountDownLatch(1)
        val value = AtomicReference<T>()
        register { value.set(it); done.countDown() }
        assertTrue("PCM operation did not settle", done.await(5, TimeUnit.SECONDS))
        return value.get()
    }

    private fun withBridge(action: (ReadAloudPcmBridge, File, ExecutorService) -> Unit) {
        val root = Files.createTempDirectory("foreground-pcm-").toFile()
        val worker = Executors.newSingleThreadExecutor()
        val bridge = ReadAloudPcmBridge(root, worker = worker)
        try { action(bridge, root, worker) } finally {
            bridge.close()
            assertTrue(worker.awaitTermination(5, TimeUnit.SECONDS))
            root.deleteRecursively()
        }
    }

    private fun open(bridge: ReadAloudPcmBridge, system: Boolean = false): String =
        checkNotNull(await<String?> { bridge.open("book", if (system) null else 16_000,
            if (system) null else 1, system, it) })

    @Test fun ordinaryPcmUsesTheRegisteredGrowingFileAndFinalRealDuration() = withBridge { bridge, root, _ ->
        val path = open(bridge)
        val file = File(path)
        val pcm = checkNotNull(bridge.stream(path))
        assertEquals(NativeNarrationCache.scope("book"), file.parentFile.name)
        assertEquals(44L, NativeNarrationCache.usage(root).pinnedBytes)
        assertTrue(await<Boolean> { bridge.append(path, ByteArray(6400), it) })
        assertEquals(0L, pcm.durationMs)
        assertEquals(6400, pcm.readAt(44, ByteArray(6400), 0, 6400))
        assertTrue(await<Boolean> { bridge.end(path, true, it) })
        assertEquals(200L, pcm.durationMs)
        val header = ByteArray(44)
        assertEquals(44, pcm.readAt(0, header, 0, header.size))
        assertEquals(6400, ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN).getInt(40))
        assertTrue(await<Boolean> { bridge.release(path, it) })
        assertNull(bridge.stream(path))
        assertFalse(file.exists())
        assertEquals(0L, NativeNarrationCache.usage(root).pinnedBytes)
    }

    @Test fun onlyTheCreatingBridgeCanAppendFinishOrDeleteItsFile() = withBridge { owner, root, _ ->
        val otherWorker = Executors.newSingleThreadExecutor()
        val other = ReadAloudPcmBridge(root, worker = otherWorker)
        try {
            val path = open(owner)
            val external = File(root, "external.wav").apply { writeText("keep") }
            for (candidate in listOf(path, external.absolutePath, "../external.wav")) {
                assertFalse(await<Boolean> { other.append(candidate, byteArrayOf(1, 2), it) })
                assertFalse(await<Boolean> { other.end(candidate, true, it) })
                assertTrue(await<Boolean> { other.release(candidate, it) })
            }
            assertTrue(File(path).isFile)
            assertEquals("keep", external.readText())
            assertFalse(checkNotNull(owner.stream(path)).failed)
            assertTrue(await<Boolean> { owner.append(path, byteArrayOf(1, 2), it) })
        } finally { other.close(); assertTrue(otherWorker.awaitTermination(5, TimeUnit.SECONDS)) }
    }

    @Test fun vendorBuffersAreCopiedBeforeTheirAsynchronousWrite() = withBridge { bridge, _, worker ->
        val path = open(bridge)
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        worker.execute { entered.countDown(); release.await(5, TimeUnit.SECONDS) }
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        val vendor = byteArrayOf(1, 2, 3, 4)
        val appended = CountDownLatch(1)
        val success = AtomicReference<Boolean>()
        bridge.append(path, vendor) { success.set(it); appended.countDown() }
        vendor.fill(0)
        release.countDown()
        assertTrue(appended.await(5, TimeUnit.SECONDS))
        assertEquals(true, success.get())
        val actual = ByteArray(4)
        assertEquals(4, checkNotNull(bridge.stream(path)).readAt(44, actual, 0, 4))
        assertArrayEquals(byteArrayOf(1, 2, 3, 4), actual)
    }

    @Test fun systemAudioIsClaimedOnceAndAnnouncesTheFirstCompleteFrameOnce() = withBridge { bridge, _, _ ->
        val path = open(bridge, system = true)
        val count = AtomicInteger()
        val first = CountDownLatch(1)
        val audio = checkNotNull(bridge.systemAudio(path) { count.incrementAndGet(); first.countDown() })
        assertNull(bridge.systemAudio(path) {})
        audio.begin(16_000, 2, 1)
        audio.available(byteArrayOf(1))
        assertFalse(first.await(50, TimeUnit.MILLISECONDS))
        audio.available(byteArrayOf(2, 3, 4))
        assertTrue(first.await(5, TimeUnit.SECONDS))
        audio.available(byteArrayOf(5, 6))
        assertTrue(await<Boolean> { bridge.end(path, true, it) })
        assertEquals(1, count.get())
        assertTrue(checkNotNull(bridge.stream(path)).hasAudio)
        val ordinary = open(bridge)
        assertNull(bridge.systemAudio(ordinary) {})
    }

    @Test fun messengerBoundariesPreventCrossEngineSystemAudioClaims() = withBridge { bridge, root, _ ->
        val first = messenger()
        val second = messenger()
        val otherWorker = Executors.newSingleThreadExecutor()
        val other = ReadAloudPcmBridge(root, worker = otherWorker)
        ReadAloudPcmStreams.register(first, bridge)
        ReadAloudPcmStreams.register(second, other)
        try {
            val path = open(bridge, system = true)
            assertNull(ReadAloudPcmStreams.systemAudio(second, path) {})
            assertNotNull(ReadAloudPcmStreams.systemAudio(first, path) {})
            ReadAloudPcmStreams.unregister(first, bridge)
            assertNull(ReadAloudPcmStreams.systemAudio(first, path) {})
        } finally {
            ReadAloudPcmStreams.unregister(first, bridge)
            ReadAloudPcmStreams.unregister(second, other)
            other.close(); assertTrue(otherWorker.awaitTermination(5, TimeUnit.SECONDS))
        }
    }

    @Test fun unsupportedSystemCallbacksLeaveTheCompleteFileFallbackInCharge() = withBridge { bridge, _, _ ->
        val path = open(bridge, system = true)
        val first = AtomicInteger()
        val audio = checkNotNull(bridge.systemAudio(path) { first.incrementAndGet() })
        audio.begin(16_000, 4, 1)
        audio.available(ByteArray(64))
        assertFalse(await<Boolean> { bridge.end(path, true, it) })
        assertEquals(0, first.get())
        assertTrue(checkNotNull(bridge.stream(path)).failed)
    }

    @Test fun lateSystemCallbacksCannotInvalidateAnAlreadyCompletedStream() = withBridge { bridge, _, _ ->
        val path = open(bridge, system = true)
        val audio = checkNotNull(bridge.systemAudio(path) {})
        audio.begin(16_000, 2, 1)
        audio.available(ByteArray(3200))
        assertTrue(await<Boolean> { bridge.end(path, true, it) })
        audio.begin(8000, 4, 1)
        audio.available(byteArrayOf(1, 2))
        assertFalse(await<Boolean> { bridge.end(path, true, it) })
        val pcm = checkNotNull(bridge.stream(path))
        assertFalse(pcm.failed)
        assertEquals(100L, pcm.durationMs)
    }

    @Test fun missingOrUnsupportedFormatsNeverCreateAStream() = withBridge { bridge, root, _ ->
        for ((rate, channels) in listOf(null to null, 4000 to 1, 16_000 to 3)) {
            assertNull(await<String?> { bridge.open("book", rate, channels, result = it) })
        }
        assertEquals(0L, NativeNarrationCache.usage(root).totalBytes)
    }

    @Test fun oversizedAppendAndIncompleteFramesFailInsteadOfPublishingSuccess() = withBridge { bridge, _, _ ->
        val oversized = open(bridge)
        assertFalse(await<Boolean> { bridge.append(oversized, ByteArray(1024 * 1024 + 1), it) })
        assertTrue(checkNotNull(bridge.stream(oversized)).failed)
        val truncated = open(bridge)
        assertTrue(await<Boolean> { bridge.append(truncated, byteArrayOf(1, 2, 3), it) })
        assertFalse(await<Boolean> { bridge.end(truncated, true, it) })
        assertTrue(checkNotNull(bridge.stream(truncated)).failed)
    }

    @Test fun rejectedWriteFailsTheReaderAndReleaseStillDrainsTheFullQueue() {
        val root = Files.createTempDirectory("foreground-pcm-full-").toFile()
        val worker = ThreadPoolExecutor(1, 1, 0, TimeUnit.MILLISECONDS, ArrayBlockingQueue(2))
        val bridge = ReadAloudPcmBridge(root, worker = worker)
        val release = CountDownLatch(1)
        try {
            val path = open(bridge)
            val entered = CountDownLatch(1)
            worker.execute { entered.countDown(); release.await(5, TimeUnit.SECONDS) }
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            val writes = CountDownLatch(3)
            repeat(3) { bridge.append(path, byteArrayOf(1, 2)) { writes.countDown() } }
            assertTrue(checkNotNull(bridge.stream(path)).failed)
            val released = CountDownLatch(1)
            bridge.release(path) { assertTrue(it); released.countDown() }
            release.countDown()
            assertTrue(writes.await(5, TimeUnit.SECONDS))
            assertTrue(released.await(5, TimeUnit.SECONDS))
            assertFalse(File(path).exists())
        } finally {
            release.countDown(); bridge.close()
            assertTrue(worker.awaitTermination(5, TimeUnit.SECONDS))
            root.deleteRecursively()
        }
    }

    @Test fun failureAndDetachmentWakeReadersAndReleaseRegisteredDiskUsage() = withBridge { bridge, root, worker ->
        val path = open(bridge)
        assertTrue(await<Boolean> { bridge.append(path, byteArrayOf(1, 2), it) })
        val pcm = checkNotNull(bridge.stream(path))
        val reader = Executors.newSingleThreadExecutor()
        try {
            val entered = CountDownLatch(1)
            val waiting = reader.submit<Boolean> {
                entered.countDown()
                try { pcm.readAt(46, ByteArray(2), 0, 2); false } catch (_: IOException) { true }
            }
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            bridge.close()
            assertTrue(waiting.get(5, TimeUnit.SECONDS))
            assertTrue(worker.awaitTermination(5, TimeUnit.SECONDS))
            assertNull(bridge.stream(path))
            assertFalse(File(path).exists())
            assertEquals(0L, NativeNarrationCache.usage(root).pinnedBytes)
        } finally { reader.shutdownNow() }
    }

    private fun messenger(): BinaryMessenger = Proxy.newProxyInstance(
        BinaryMessenger::class.java.classLoader, arrayOf(BinaryMessenger::class.java),
    ) { proxy, method, arguments ->
        when (method.name) {
            "hashCode" -> System.identityHashCode(proxy)
            "equals" -> proxy === arguments?.get(0)
            "toString" -> "test-messenger"
            else -> null
        }
    } as BinaryMessenger
}
