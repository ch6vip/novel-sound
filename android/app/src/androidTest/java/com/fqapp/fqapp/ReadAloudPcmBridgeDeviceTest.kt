package com.fqapp.fqapp

import android.net.Uri
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Collections
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.*
import org.junit.Test

/** Real foreground plugin and Media3 using silent, locally produced PCM. */
class ReadAloudPcmBridgeDeviceTest {
    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()

    private fun <T> main(action: () -> T): T {
        val task = FutureTask(action)
        instrumentation.runOnMainSync(task)
        return task.get(10, TimeUnit.SECONDS)
    }

    private fun invoke(plugin: NativePlayerPlugin, method: String, arguments: Map<String, Any>): Any? {
        val done = CountDownLatch(1)
        val value = AtomicReference<Any?>()
        val failure = AtomicReference<String?>()
        main {
            plugin.onMethodCall(MethodCall(method, arguments), object : MethodChannel.Result {
                override fun success(result: Any?) { value.set(result); done.countDown() }
                override fun error(code: String, message: String?, details: Any?) {
                    failure.set("$code $message"); done.countDown()
                }
                override fun notImplemented() { failure.set("method unavailable"); done.countDown() }
            })
        }
        assertTrue("$method must settle", done.await(10, TimeUnit.SECONDS))
        assertNull("$method failed", failure.get())
        return value.get()
    }

    private fun await(message: String, check: () -> Boolean) {
        val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
        while (System.nanoTime() < until) {
            if (check()) return
            Thread.sleep(30)
        }
        assertTrue(message, check())
    }

    @Test fun compressedMp3StartsBeforeEof() = compressedStartsBeforeEof("tone.mp3", "audio/mpeg")
    @Test fun compressedAdtsAacStartsBeforeEof() = compressedStartsBeforeEof("tone.aac", "audio/aac")
    @Test fun compressedOggOpusStartsBeforeEof() = compressedStartsBeforeEof("tone.opus", "audio/ogg")
    @Test fun compressedFlacStartsBeforeEof() = compressedStartsBeforeEof("tone.flac", "audio/flac")
    @Test fun progressivePcmWavStartsBeforeEof() = compressedStartsBeforeEof("synthetic.wav", "audio/wav", silentWav(6 * 32_000))

    private fun compressedStartsBeforeEof(asset: String, expectedMime: String, generatedBytes: ByteArray? = null) {
        val context = instrumentation.targetContext
        val plugin = NativePlayerPlugin()
        val engine = main { FlutterEngine(context).also { it.plugins.add(plugin) } }
        val durations = Collections.synchronizedList(mutableListOf<Long>())
        val position = AtomicLong()
        val error = AtomicReference<String?>()
        main {
            NativePlayerPlugin::class.java.getDeclaredField("eventSink").also { it.isAccessible = true }
                .set(plugin, object : EventChannel.EventSink {
                    override fun success(event: Any?) {
                        val data = event as? Map<*, *> ?: return
                        when (data["type"]) {
                            "position" -> position.set((data["value"] as Number).toLong())
                            "duration" -> durations.add((data["value"] as Number).toLong())
                            "error" -> error.set("compressed Media3 decoder failed")
                        }
                    }
                    override fun error(code: String, message: String?, details: Any?) { error.set(code) }
                    override fun endOfStream() {}
                })
        }
        // The deliberately wrong hint verifies that actual bytes select the format.
        val path = invoke(plugin, "readAloudOpenEncoded", mapOf(
            "bookId" to "encoded-$asset-${UUID.randomUUID()}", "mimeType" to "video/mp4",
        )) as String
        val bytes = generatedBytes ?: instrumentation.context.assets.open("read_aloud_encoded/$asset").use { it.readBytes() }
        var player: Int? = null
        try {
            val split = bytes.size * 4 / 5
            val accepted = invoke(plugin, "readAloudAppendEncoded", mapOf(
                "path" to path, "bytes" to bytes.copyOfRange(0, split),
            )) as Map<*, *>
            assertEquals(true, accepted["accepted"]); assertEquals(true, accepted["ready"])
            assertEquals(expectedMime, accepted["mimeType"])
            val result = invoke(plugin, "create", mapOf(
                "cdnUrl" to Uri.fromFile(File(path)).toString(), "keyHex" to "",
                "audioOnly" to true, "readAloudProcessing" to true,
            )) as Map<*, *>
            player = (result["playerId"] as Number).toInt()
            invoke(plugin, "setVolume", mapOf("id" to player, "volume" to 0.0))
            invoke(plugin, "play", mapOf("id" to player))
            await("$asset must actually advance in Media3 before endEncoded") {
                assertNull(error.get()); position.get() >= 250
            }
            assertTrue("$asset provisional metadata must stay hidden", durations.isEmpty())
            assertTrue("$asset producer must still be incomplete", File(path).length() < bytes.size)
            val tail = invoke(plugin, "readAloudAppendEncoded", mapOf(
                "path" to path, "bytes" to bytes.copyOfRange(split, bytes.size),
            )) as Map<*, *>
            assertEquals(true, tail["accepted"])
            assertEquals(true, invoke(plugin, "readAloudEndEncoded", mapOf("path" to path, "success" to true)))
            await("$asset real completed duration must reach the player event channel") {
                assertNull(error.get()); durations.any { it in 6000L..6100L }
            }
            invoke(plugin, "dispose", mapOf("id" to player)); player = null
            invoke(plugin, "readAloudReleaseEncoded", mapOf("path" to path))
            assertFalse(File(path).exists())
            val late = invoke(plugin, "readAloudAppendEncoded", mapOf("path" to path, "bytes" to bytes)) as Map<*, *>
            assertEquals(false, late["accepted"])
        } finally {
            player?.let { invoke(plugin, "dispose", mapOf("id" to it)) }
            invoke(plugin, "readAloudReleaseEncoded", mapOf("path" to path))
            main { engine.destroy() }
        }
    }

    @Test fun foregroundCreateReadsBeforeCompletionAndReopensWithoutPublishingProvisionalDuration() {
        val context = instrumentation.targetContext
        val plugin = NativePlayerPlugin()
        val engine = main { FlutterEngine(context).also { it.plugins.add(plugin) } }
        val durations = Collections.synchronizedList(mutableListOf<Long>())
        val created = Collections.synchronizedSet(mutableSetOf<Int>())
        val position = AtomicLong()
        val error = AtomicReference<String?>()
        main {
            NativePlayerPlugin::class.java.getDeclaredField("eventSink").also { it.isAccessible = true }
                .set(plugin, object : EventChannel.EventSink {
                    override fun success(event: Any?) {
                        val data = event as? Map<*, *> ?: return
                        when (data["type"]) {
                            "created" -> created.add((data["playerId"] as Number).toInt())
                            "position" -> position.set((data["value"] as Number).toLong())
                            "duration" -> durations.add((data["value"] as Number).toLong())
                            "error" -> error.set("foreground decoder failed")
                        }
                    }
                    override fun error(code: String, message: String?, details: Any?) { error.set(code) }
                    override fun endOfStream() {}
                })
        }
        val book = "foreground-device-${UUID.randomUUID()}"
        val path = invoke(plugin, "readAloudOpenPcm", mapOf(
            "bookId" to book, "sampleRate" to 16_000, "channels" to 1,
        )) as String
        fun create(start: Long = 0): Int {
            val result = invoke(plugin, "create", mapOf(
                "cdnUrl" to Uri.fromFile(File(path)).toString(), "keyHex" to "",
                "audioOnly" to true, "readAloudProcessing" to true, "startPositionMs" to start,
            )) as Map<*, *>
            val id = (result["playerId"] as Number).toInt()
            await("the existing player plugin must create its real decoder") { id in created }
            invoke(plugin, "setVolume", mapOf("id" to id, "volume" to 0.0))
            return id
        }
        var player: Int? = null
        try {
            assertEquals(true, invoke(plugin, "readAloudAppendPcm", mapOf("path" to path, "bytes" to ByteArray(4 * 32_000))))
            player = create()
            invoke(plugin, "play", mapOf("id" to player))
            await("ordinary foreground playback must advance before endPcm") {
                assertNull(error.get()); position.get() >= 250
            }
            assertTrue("a provisional RIFF length must never become a duration", durations.isEmpty())
            invoke(plugin, "pause", mapOf("id" to player))
            invoke(plugin, "dispose", mapOf("id" to player))
            position.set(0)
            player = create(600)
            invoke(plugin, "play", mapOf("id" to player))
            await("the retained producer must support a new reader at the paused offset") {
                assertNull(error.get()); position.get() >= 750
            }
            assertTrue(durations.isEmpty())
            assertEquals(true, invoke(plugin, "readAloudAppendPcm", mapOf("path" to path, "bytes" to ByteArray(32_000))))
            assertEquals(true, invoke(plugin, "readAloudEndPcm", mapOf("path" to path, "success" to true)))
            await("the final real PCM duration must reach the existing event channel") { durations.contains(5000L) }
            invoke(plugin, "dispose", mapOf("id" to player))
            player = null
            invoke(plugin, "readAloudReleasePcm", mapOf("path" to path))
            assertFalse(File(path).exists())
            assertEquals(false, invoke(plugin, "readAloudAppendPcm", mapOf("path" to path, "bytes" to byteArrayOf(1, 2))))
        } finally {
            player?.let { invoke(plugin, "dispose", mapOf("id" to it)) }
            invoke(plugin, "readAloudReleasePcm", mapOf("path" to path))
            main { engine.destroy() }
        }
    }

    @Test fun engineDetachmentDeletesItsStreamsAndLeavesUnregisteredFilesAlone() {
        val context = instrumentation.targetContext
        val plugin = NativePlayerPlugin()
        val engine = main { FlutterEngine(context).also { it.plugins.add(plugin) } }
        val unrelated = File(context.cacheDir, "foreground-unregistered-${UUID.randomUUID()}.wav")
        unrelated.writeBytes(silentWav(32_000))
        var destroyed = false
        try {
            assertEquals(false, invoke(plugin, "readAloudAppendPcm", mapOf("path" to unrelated.absolutePath, "bytes" to byteArrayOf(1, 2))))
            invoke(plugin, "readAloudReleasePcm", mapOf("path" to unrelated.absolutePath))
            assertTrue(unrelated.isFile)
            val path = invoke(plugin, "readAloudOpenPcm", mapOf("bookId" to "detach-${UUID.randomUUID()}", "sampleRate" to 16_000, "channels" to 1)) as String
            assertEquals(true, invoke(plugin, "readAloudAppendPcm", mapOf("path" to path, "bytes" to ByteArray(3200))))
            main { engine.destroy() }
            destroyed = true
            await("detachment must delete and unregister its growth file") { !File(path).exists() }
            assertTrue(unrelated.isFile)
        } finally {
            if (!destroyed) main { engine.destroy() }
            unrelated.delete()
        }
    }

    private fun silentWav(bytes: Int): ByteArray = ByteBuffer.allocate(44 + bytes)
        .order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()).putInt(36 + bytes).put("WAVEfmt ".toByteArray()).putInt(16)
            putShort(1).putShort(1).putInt(16_000).putInt(32_000).putShort(2).putShort(16)
            put("data".toByteArray()).putInt(bytes)
        }.array()
}
