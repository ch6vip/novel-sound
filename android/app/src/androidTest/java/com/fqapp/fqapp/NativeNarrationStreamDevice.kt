package com.fqapp.fqapp

import android.os.Handler
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.*

/** Device-only gate for the production spool, data source and Media3 renderer.
 * The PCM fixture is silent and entirely local. No vendor engine or download. */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal fun verifyStreamingPlayback() {
    val instrumentation = InstrumentationRegistry.getInstrumentation()
    val context = instrumentation.targetContext
    val handler = Handler(Looper.getMainLooper())
    fun <T> main(block: () -> T): T {
        val task = FutureTask(block)
        instrumentation.runOnMainSync(task)
        return task.get(10, TimeUnit.SECONDS)
    }
    val error = AtomicReference<String?>()
    fun await(message: String, condition: () -> Boolean) {
        val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
        while (System.nanoTime() < until) {
            error.get()?.let { fail("$message ($it)") }
            if (main(condition)) return
            Thread.sleep(30)
        }
        assertTrue(message, main(condition))
    }
    val directory = File(context.cacheDir, "native-stream-device-${UUID.randomUUID()}").apply { mkdirs() }
    val stream = NativeNarrationPcmStream(File(directory, "live.wav"))
    val fallback = NativeNarrationPcmStream(File(directory, "unsupported.wav"))
    val decoder = main {
        buildPlayer(context, PlayerBuildOptions.forNarrationService("stream-device", ThoughtAudioProcessor(1f, false, true))).also {
            it.volume = 0f
            it.addListener(object : Player.Listener {
                override fun onPlayerError(failure: PlaybackException) { error.set(failure.errorCodeName) }
            })
        }
    }
    var worker: TtsFileSynthesizer? = null
    try {
        stream.begin(16_000, 2, 1)
        stream.offer(ByteArray(4 * 32_000))
        main {
            decoder.setMediaSource(nativeNarrationStreamingSource(stream.file, stream))
            decoder.prepare()
            decoder.playWhenReady = true
        }
        await("Media3 must advance before the producer has finished") {
            decoder.isPlaying && decoder.currentPosition >= 250
        }
        assertEquals("the producer is deliberately still open", 0L, stream.durationMs)
        val beforeFinish = main { decoder.currentPosition }
        stream.offer(ByteArray(32_000))
        stream.finish()
        assertEquals(5000L, stream.durationMs)
        await("the same decoder continues after the final PCM chunk") { decoder.currentPosition >= beforeFinish + 150 }
        main { decoder.stop() }
        // Reopening at a page pause must neither cancel production nor consume
        // bytes needed by another Media3 data-source instance.
        main {
            decoder.setMediaSource(nativeNarrationStreamingSource(stream.file, stream), 600)
            decoder.prepare(); decoder.playWhenReady = true
        }
        await("reopening a retained stream preserves the requested position") {
            decoder.isPlaying && decoder.currentPosition >= 700
        }
        main { decoder.stop() }

        val generated = CountDownLatch(1)
        var output: File? = null
        var failure: TtsFileSynthesizer.Failure? = null
        worker = main {
            TtsFileSynthesizer(directory, { _, initialized ->
                object : TtsFileSynthesizer.Engine {
                    override fun synthesize(spec: TtsFileSynthesizer.Spec, file: File, complete: (TtsFileSynthesizer.Failure?) -> Unit): TtsFileSynthesizer.Failure? =
                        synthesizeStreaming(spec, file, null, complete)
                    override fun synthesizeStreaming(spec: TtsFileSynthesizer.Spec, file: File, audio: TtsFileSynthesizer.Audio?, complete: (TtsFileSynthesizer.Failure?) -> Unit): TtsFileSynthesizer.Failure? {
                        audio?.begin(16_000, 4, 1) // unsupported float callback
                        audio?.available(ByteArray(64))
                        file.writeBytes(narrationDeviceWav(3 * 32_000))
                        complete(null)
                        return null
                    }
                    override fun close(failedFile: File?) {}
                }.also { handler.post { initialized(true) } }
            }, { task -> handler.post { task() }; Unit }, { task ->
                val timeout = Runnable { task() }
                handler.postDelayed(timeout, 5000)
                val cancel: () -> Unit = { handler.removeCallbacks(timeout) }
                cancel
            }).also { synth ->
                synth.synthesize(TtsFileSynthesizer.Spec("fallback", "测试", null, null, 1f, 1f), object : TtsFileSynthesizer.Audio {
                    override fun begin(sampleRate: Int, encoding: Int, channels: Int) = fallback.begin(sampleRate, encoding, channels)
                    override fun available(bytes: ByteArray) = fallback.offer(bytes)
                }) { file, problem -> output = file; failure = problem; generated.countDown() }
            }
        }
        assertTrue(generated.await(10, TimeUnit.SECONDS))
        assertNull(failure)
        assertFalse("unsupported callbacks must leave file fallback available", fallback.hasAudio)
        val fullFile = checkNotNull(output)
        main {
            decoder.setMediaItem(MediaItem.fromUri(android.net.Uri.fromFile(fullFile)))
            decoder.prepare(); decoder.playWhenReady = true
        }
        await("the ordinary full-file fallback must really decode and advance") {
            decoder.isPlaying && decoder.currentPosition >= 250
        }
    } finally {
        main { worker?.close(); decoder.release() }
        stream.close(); fallback.close()
        directory.listFiles().orEmpty().forEach { it.delete() }
        directory.delete()
    }
}

private fun narrationDeviceWav(bytes: Int): ByteArray =
    ByteBuffer.allocate(44 + bytes).order(ByteOrder.LITTLE_ENDIAN).apply {
        put("RIFF".toByteArray()).putInt(36 + bytes).put("WAVEfmt ".toByteArray()).putInt(16)
        putShort(1).putShort(1).putInt(16_000).putInt(32_000).putShort(2).putShort(16)
        put("data".toByteArray()).putInt(bytes)
    }.array()
