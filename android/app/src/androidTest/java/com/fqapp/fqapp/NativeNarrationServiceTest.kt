package com.fqapp.fqapp

import android.content.Intent
import android.os.Build
import android.media.AudioManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.MediaPlayer
import android.os.PowerManager
import android.os.Handler
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.PlaybackException
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.embedding.engine.FlutterEngine
import java.io.File
import java.net.ServerSocket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CompletableFuture
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Device gate: real service + decoder + HTTP synthesis after the real engine dies.
 * The fixture serves silence, needs no installed TTS voice or external service.
 */
class NativeNarrationServiceTest {
    @Test fun scriptedSpeechPublishesPcmBeforeTheFinalServerEvent() = verifyScriptStreaming()

    @Test fun scriptFetchesDynamicVoicesBeforeStreaming() = verifyScriptStreaming(dynamic = true)

    @Test fun decoderPlaysWhilePcmSynthesisIsStillInProgress() = verifyStreamingPlayback()

    @androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
    @Test fun compressedHttpAudioStartsBeforeEofAndPublishesCompleteCache() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        fun <T> main(block: () -> T): T {
            val task = FutureTask(block)
            instrumentation.runOnMainSync(task)
            return task.get(10, TimeUnit.SECONDS)
        }
        val failure = AtomicReference<String?>()
        fun await(message: String, check: () -> Boolean) {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
            while (System.nanoTime() < deadline) {
                assertNull(message, failure.get())
                if (main(check)) return
                Thread.sleep(30)
            }
            assertTrue(message, main(check))
        }
        val bytes = instrumentation.context.assets.open("read_aloud_encoded/tone.mp3").use { it.readBytes() }
        val id = "compressed-native-${UUID.randomUUID()}"
        val socket = ServerSocket(0, 1, java.net.InetAddress.getByName("127.0.0.1"))
        val tail = CountDownLatch(1)
        val server = FutureTask {
            socket.accept().use { client ->
                val request = client.getInputStream().bufferedReader().let { reader ->
                    val first = reader.readLine()
                    while (!reader.readLine().isNullOrEmpty()) { /* headers */ }
                    first
                }
                val split = bytes.size * 4 / 5
                client.getOutputStream().apply {
                    write("HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: ${bytes.size}\r\nConnection: close\r\n\r\n".toByteArray())
                    write(bytes, 0, split); flush()
                    check(tail.await(25, TimeUnit.SECONDS))
                    write(bytes, split, bytes.size - split); flush()
                }
                request
            }
        }
        val clip = NativeNarrationQueue.Clip(java.security.MessageDigest.getInstance("SHA-256")
            .digest(id.toByteArray()).joinToString("") { "%02x".format(it) }, 0, 2,
            JSONObject().put("kind", "http").put("text", "测试").put("method", "GET")
                .put("url", "http://127.0.0.1:${socket.localPort}/compressed")
                .put("headers", JSONObject()).put("allowLocalTarget", true).put("timeoutMs", 30_000).toString())
        val audio = main { NativeNarrationAudio(context, Handler(Looper.getMainLooper()), bookId = id) }
        val decoder = main {
            buildPlayer(context, PlayerBuildOptions.forNarrationService(id, ThoughtAudioProcessor(1f, false, true))).also {
                it.volume = 0f
                it.addListener(object : Player.Listener {
                    override fun onPlayerError(error: PlaybackException) { failure.set(error.errorCodeName) }
                })
            }
        }
        val first = CompletableFuture<File>()
        val complete = CompletableFuture<File>()
        val root = File(context.cacheDir, "native-narration/audio")
        val scope = NativeNarrationCache.scope(id)
        try {
            Thread(server, "native-compressed-fixture").apply { isDaemon = true; start() }
            main {
                audio.retain(setOf(clip.key))
                audio.obtain(clip) { file, error ->
                    if (file == null) first.completeExceptionally(IllegalStateException(error)) else first.complete(file)
                }
            }
            val spool = first.get(20, TimeUnit.SECONDS)
            val stream = main { checkNotNull(audio.streaming(spool)) }
            assertEquals("audio/mpeg", stream.mimeType)
            main {
                assertFalse(audio.cached(clip))
                decoder.setMediaSource(nativeNarrationStreamingSource(spool, stream))
                decoder.prepare(); decoder.playWhenReady = true
                audio.awaitStreamingFile(spool) { file, error ->
                    if (file == null) complete.completeExceptionally(IllegalStateException(error)) else complete.complete(file)
                }
            }
            await("the real native HTTP producer must play MP3 before its withheld tail") {
                decoder.isPlaying && decoder.currentPosition >= 250
            }
            assertEquals(1L, tail.count)
            assertEquals(0L, stream.durationMs)
            assertFalse(complete.isDone)
            assertTrue(spool.length() < bytes.size)
            tail.countDown()
            assertEquals("GET /compressed HTTP/1.1", server.get(5, TimeUnit.SECONDS))
            val cached = complete.get(20, TimeUnit.SECONDS)
            assertArrayEquals("the native cache must preserve compressed bytes", bytes, cached.readBytes())
            main {
                assertTrue(audio.cached(clip))
                decoder.stop()
                decoder.setMediaItem(MediaItem.fromUri(android.net.Uri.fromFile(cached)))
                decoder.prepare(); decoder.playWhenReady = true
            }
            await("the complete-file path must also decode without a network request") {
                decoder.isPlaying && decoder.currentPosition >= 250
            }
            main { decoder.stop(); audio.close() }
            assertFalse("closing the native owner releases its growth file", spool.exists())
            NativeNarrationCache.clearBook(root, scope)
            assertTrue("clearing this isolated book removes its final cache", File(root, scope).listFiles().orEmpty().isEmpty())
        } finally {
            tail.countDown(); socket.close()
            main { decoder.release(); audio.close() }
            NativeNarrationCache.clearBook(root, scope)
        }
    }

    @Test fun engineDestructionDoesNotCancelNativeNextChapterSynthesis() = verifyService(paginate = false)

    @Test fun livePaginationPausesAndResumesAfterEngineDestruction() = verifyService(paginate = true)

    private fun verifyService(paginate: Boolean) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        fun <T> main(block: () -> T): T {
            val task = FutureTask(block)
            instrumentation.runOnMainSync(task)
            return task.get(10, TimeUnit.SECONDS)
        }
        fun awaitState(message: String, check: () -> Boolean) {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
            while (System.nanoTime() < deadline) {
                if (main(check)) return
                Thread.sleep(50)
            }
            assertTrue(message, main(check))
        }
        fun snapshot() = NativeNarrationService.instance?.snapshot()
        fun position() = (snapshot()?.get("positionMs") as? Number)?.toLong() ?: 0
        fun mixPlaying(expected: Boolean): Boolean {
            val state = snapshot() ?: return false
            assertEquals("native background layers must not report a playback error", false, state["mixError"])
            return state["mixMusicPlaying"] == expected && state["mixEffectPlaying"] == expected
        }
        fun shell(command: String): String = android.os.ParcelFileDescriptor.AutoCloseInputStream(
            instrumentation.uiAutomation.executeShellCommand(command)
        ).use { it.readBytes().toString(Charsets.UTF_8) }
        val socket = ServerSocket(0, 4, java.net.InetAddress.getByName("127.0.0.1"))
        val firstRequested = CountDownLatch(1)
        val releaseAudio = CountDownLatch(1)
        val secondRequested = CountDownLatch(1)
        val pcmBytes = 12 * 32_000
        val body = ByteBuffer.allocate(44 + pcmBytes).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()); putInt(36 + pcmBytes); put("WAVEfmt ".toByteArray())
            putInt(16); putShort(1); putShort(1); putInt(16_000); putInt(32_000)
            putShort(2); putShort(16); put("data".toByteArray()); putInt(pcmBytes)
        }.array()
        val server = Thread {
            try {
                repeat(2) { index ->
                    socket.accept().use { client ->
                        val reader = client.getInputStream().bufferedReader()
                        while (!reader.readLine().isNullOrEmpty()) { /* request headers */ }
                        if (index == 0) firstRequested.countDown() else secondRequested.countDown()
                        releaseAudio.await(15, TimeUnit.SECONDS)
                        client.getOutputStream().apply {
                            write("HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n".toByteArray())
                            write(body); flush()
                        }
                    }
                }
            } catch (_: Exception) { /* teardown closes the socket */ }
        }.apply { isDaemon = true; start() }
        val owner = "test_${UUID.randomUUID()}"
        val directory = File(NativeNarrationService.root(context), owner).apply { mkdirs() }
        val chapters = JSONArray()
        for (index in 0..1) {
            chapters.put(JSONObject().put("id", "$index").put("title", "$index"))
            val recipe = JSONObject().put("kind", "http").put("method", "GET")
                .put("url", "http://127.0.0.1:${socket.localPort}/$index")
                .put("headers", JSONObject()).put("allowLocalTarget", true).put("timeoutMs", 20_000)
            File(directory, "$index.json").writeText(JSONObject().put("id", "$index")
                .put("title", "$index").put("text", "测试")
                .put("clips", JSONArray().put(JSONObject().put("start", 0).put("end", 2)
                    .put("key", java.security.MessageDigest.getInstance("SHA-256")
                        .digest("$owner:$index".toByteArray()).joinToString("") { "%02x".format(it) })
                    .put("recipe", recipe))).toString())
        }
        File(directory, "manifest.json").writeText(JSONObject().put("version", 1)
            .put("owner", owner).put("bookId", owner).put("title", "原生队列测试")
            .put("count", 2).put("chapters", chapters).toString())
        // Keep the detached-engine mix test quiet while exercising real asset decoders.
        val initialOptions = if (paginate) NativeNarrationOptions(wakeLock = true,
            mix = NativeNarrationMixSettings(score = "dawn", effect = "rain",
                musicVolume = 0.01f, effectVolume = 0.01f)) else null
        var engine: FlutterEngine? = null
        val started = CountDownLatch(1)
        var error: String? = null
        try {
            if (Build.VERSION.SDK_INT >= 29) instrumentation.uiAutomation.adoptShellPermissionIdentity()
            engine = main { FlutterEngine(context).also { it.plugins.add(NativePlayerPlugin()) } }
            main {
                NativeNarrationService.start(context, directory.path, 0, 0, 0, true,
                    options = initialOptions?.toJson()?.toString()) {
                    error = it; started.countDown()
                }
            }
            assertTrue(started.await(10, TimeUnit.SECONDS)); assertNull(error)
            assertTrue(firstRequested.await(10, TimeUnit.SECONDS))
            main { engine?.destroy(); engine = null }
            releaseAudio.countDown()
            awaitState("decoder must advance after engine destruction") {
                snapshot()?.get("playing") == true && position() >= 1500
            }
            val service = main { NativeNarrationService.instance!! }
            val lock = service.javaClass.getDeclaredField("lock").apply { isAccessible = true }
                .get(service) as PowerManager.WakeLock
            val wifiLock = service.javaClass.getDeclaredField("wifiLock").apply { isAccessible = true }
                .get(service) as? android.net.wifi.WifiManager.WifiLock
            assertTrue("playback holds the CPU wake lock", lock.isHeld)
            if (paginate) {
                awaitState("both built-in background layers must play after engine destruction") {
                    snapshot()?.get("playing") == true && mixPlaying(true)
                }
                fun privateValue(owner: Any, name: String): Any? = owner.javaClass
                    .getDeclaredField(name).apply { isAccessible = true }.get(owner)
                val loops = main {
                    val mix = checkNotNull(privateValue(service, "mix"))
                    listOf("music", "effect").map { layer ->
                        privateValue(checkNotNull(privateValue(mix, layer)), "loop") as NarrationLoop
                    }
                }
                val mixPlayers = main { loops.map { checkNotNull(privateValue(it, "player")) as MediaPlayer } }
                fun assertSameMixPlayers() {
                    loops.forEachIndexed { index, loop ->
                        assertSame("pause and resume must retain each background decoder", mixPlayers[index],
                            privateValue(loop, "player"))
                    }
                }
                main { service.command("pause") }
                awaitState("manual pause must pause narration and both background layers") {
                    snapshot()?.get("playing") == false && snapshot()?.get("wantPlay") == false && mixPlaying(false)
                }
                val pausedAt = main { position() }
                Thread.sleep(300)
                main {
                    assertEquals("paused narration must retain its position", pausedAt, position())
                    assertTrue("background layers must stay paused", mixPlaying(false))
                    assertSameMixPlayers()
                    service.command("play")
                }
                awaitState("resume must restore narration and both background layers") {
                    snapshot()?.get("playing") == true && mixPlaying(true) && position() > pausedAt + 150
                }
                main { assertSameMixPlayers() }
                // Reset the fixture position so the existing midpoint gate stays independent
                // of asynchronous asset preparation and pause/resume timing on this device.
                main { service.command("seek", positionMs = 1500) }
                val configured = CountDownLatch(1)
                val layout = NativeNarrationOptions(readByPage = true, wakeLock = true,
                    pageChapterId = "0", pageRanges = listOf(0..0, 1..1), mix = initialOptions!!.mix)
                main {
                    service.configure(layout.toJson()) {
                        error = it
                        configured.countDown()
                    }
                }
                assertTrue(configured.await(10, TimeUnit.SECONDS))
                assertNull(error)
                val saved = JSONObject(File(directory, "playback-options.json").readText())
                assertEquals(layout, NativeNarrationOptions.fromJson(saved))
                // This 12-second recording has two characters and no provider marks.
                // The decoder must stop at the estimated midpoint, keeping play intent.
                awaitState("layout change pauses inside the same recording") {
                    val state = snapshot()
                    state?.get("playing") == false && state["wantPlay"] == true &&
                        state["loading"] == false && position() in 5900L..6900L && mixPlaying(false)
                }
                val pageEnd = main { position() }
                awaitState("page two resumes from the page boundary") {
                    snapshot()?.get("playing") == true && position() in (pageEnd + 150)..(pageEnd + 1800) && mixPlaying(true)
                }
                assertEquals(0, main { snapshot()?.get("chapter") })
                main { assertSameMixPlayers() }
                main { service.command("stop") }
                awaitState("page test releases native service") { NativeNarrationService.instance == null }
                assertFalse(lock.isHeld)
                assertFalse("page test releases the Wi-Fi wake lock", wifiLock?.isHeld == true)
                main {
                    loops.forEachIndexed { index, loop ->
                        assertNull("stop must detach each background decoder", privateValue(loop, "player"))
                        val state = loop.snapshot()
                        assertNull("stop must clear the selected background track", state["trackId"])
                        assertEquals(false, state["playing"])
                        assertEquals(false, state["loading"])
                        assertEquals(false, state["seekable"])
                        var released = false
                        try { mixPlayers[index].isPlaying } catch (_: IllegalStateException) { released = true }
                        assertTrue("stop must release the real MediaPlayer", released)
                    }
                }
                return
            }
            main { service.command("pause") }
            val pausedAt = main { position() }
            assertTrue("pause preserves an in-file position", pausedAt >= 1500)
            Thread.sleep(300)
            assertEquals(pausedAt, main { position() })
            main { service.command("play") }
            awaitState("resume prepares the retained audio file") { snapshot()?.get("playing") == true }
            val resumedAt = main { position() }
            assertTrue("resume must not restart the clip: paused=$pausedAt resumed=$resumedAt",
                resumedAt >= pausedAt - 100 && resumedAt <= pausedAt + 1000)
            awaitState("resumed decoder advances") { position() > pausedAt + 150 }
            shell("input keyevent 223")
            val lockedAt = main { position() }
            awaitState("screen-off playback must continue") { position() > lockedAt + 200 }
            shell("input keyevent 224")
            if (Build.VERSION.SDK_INT >= 26) {
                val audio = context.getSystemService(AudioManager::class.java)
                val notification = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                    .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).build())
                    .setOnAudioFocusChangeListener({ }, android.os.Handler(android.os.Looper.getMainLooper()))
                    .build()
                try {
                    assertEquals(AudioManager.AUDIOFOCUS_REQUEST_GRANTED, main { audio.requestAudioFocus(notification) })
                    val notifiedAt = main { position() }
                    awaitState("duckable notification must not pause narration") {
                        snapshot()?.get("playing") == true && position() > notifiedAt + 350
                    }
                } finally {
                    main { audio.abandonAudioFocusRequest(notification) }
                }
                val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build())
                    .setOnAudioFocusChangeListener({ }, android.os.Handler(android.os.Looper.getMainLooper()))
                    .build()
                try {
                    assertEquals(AudioManager.AUDIOFOCUS_REQUEST_GRANTED, main { audio.requestAudioFocus(request) })
                    awaitState("temporary focus loss pauses native playback") { snapshot()?.get("wantPlay") == false }
                } finally {
                    main { audio.abandonAudioFocusRequest(request) }
                }
                awaitState("focus gain resumes the interrupted session") { snapshot()?.get("playing") == true }
            }
            // This protected system event requires the userdebug emulator's root
            // shell. A real phone must exercise it by disconnecting its headset.
            val broadcast = shell("su 0 am broadcast -a android.media.AUDIO_BECOMING_NOISY -p ${context.packageName}")
            assertTrue("system noisy event must be delivered: $broadcast", broadcast.contains("Broadcast completed"))
            awaitState("headset disconnect pauses playback") {
                snapshot()?.get("wantPlay") == false && snapshot()?.get("ended") == false
            }
            main { service.command("play"); service.command("seek", positionMs = 11_500) }
            assertTrue("next chapter must be synthesized without a Flutter engine", secondRequested.await(10, TimeUnit.SECONDS))
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            var advanced = false
            while (!advanced && System.nanoTime() < deadline) {
                advanced = main { NativeNarrationService.instance?.snapshot()?.get("chapter") == 1 }
                if (!advanced) Thread.sleep(50)
            }
            assertTrue(advanced)
            main { NativeNarrationService.instance?.command("pause") }
            assertEquals(false, main { snapshot()?.get("wantPlay") })
            main { service.command("play"); service.command("sleep", positionMs = 300) }
            awaitState("sleep deadline pauses native playback") { snapshot()?.get("wantPlay") == false }
            main { service.command("stop") }
            awaitState("stop destroys the foreground service") { NativeNarrationService.instance == null }
            assertFalse("stop releases the CPU wake lock", lock.isHeld)
            assertFalse("stop releases the Wi-Fi wake lock", wifiLock?.isHeld == true)
        } finally {
            releaseAudio.countDown()
            main { engine?.destroy(); context.stopService(Intent(context, NativeNarrationService::class.java)) }
            instrumentation.waitForIdleSync()
            socket.close(); server.join(1000)
            context.getSharedPreferences("native-narration", 0).edit().remove("plan").commit()
            directory.deleteRecursively()
            if (Build.VERSION.SDK_INT >= 29) instrumentation.uiAutomation.dropShellPermissionIdentity()
        }
    }
}
