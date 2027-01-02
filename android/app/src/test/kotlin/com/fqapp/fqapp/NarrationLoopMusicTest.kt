package com.fqapp.fqapp

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import org.junit.Assert.*
import org.junit.Test
import org.mockito.ArgumentMatchers.any
import org.mockito.ArgumentMatchers.anyInt
import org.mockito.Mockito.*
import org.mockito.Mockito.`when` as whenever
import java.io.File
import java.nio.file.Files

class NarrationLoopMusicTest {
    private class Player {
        val native = mock(MediaPlayer::class.java)
        var playing = false
        var position = 0
        var prepared: MediaPlayer.OnPreparedListener? = null
        var completed: MediaPlayer.OnCompletionListener? = null
        init {
            whenever(native.isPlaying).thenAnswer { playing }
            whenever(native.duration).thenReturn(10_000)
            whenever(native.currentPosition).thenAnswer { position }
            doAnswer { playing = true; null }.`when`(native).start()
            doAnswer { playing = false; null }.`when`(native).pause()
            doAnswer { playing = false; null }.`when`(native).release()
            doAnswer { position = it.getArgument(0); null }.`when`(native).seekTo(anyInt())
            doAnswer { prepared = it.getArgument(0); null }.`when`(native).setOnPreparedListener(any())
            doAnswer { completed = it.getArgument(0); null }.`when`(native).setOnCompletionListener(any())
        }
    }

    private class Fixture {
        val directory = Files.createTempDirectory("narration-loop-music-test-").toFile()
        val context = mock(Context::class.java)
        val players = mutableListOf<Player>()
        var completions = 0
        val loop = NarrationLoop(emptySet(), { fail("Unexpected media error") }, { completions++ }) {
            Player().also { players += it }.native
        }
        val current get() = players.last()
        init { whenever(context.filesDir).thenReturn(directory) }
        fun select(id: String, allowed: Boolean = true, volume: Float = .22f) {
            val file = File(directory, "read-aloud-music/$id.mp3")
            file.parentFile!!.mkdirs()
            if (!file.exists()) file.writeBytes(byteArrayOf(1))
            loop.updateLocal(context, file.path, id, volume, false, allowed)
        }
        fun ready() { current.prepared!!.onPrepared(current.native) }
        fun close() { loop.reset(); directory.deleteRecursively() }
    }

    private fun fixture(block: (Fixture) -> Unit) {
        mockConstruction(AudioAttributes.Builder::class.java) { builder, _ ->
            whenever(builder.setUsage(anyInt())).thenReturn(builder)
            whenever(builder.setContentType(anyInt())).thenReturn(builder)
            whenever(builder.build()).thenReturn(mock(AudioAttributes::class.java))
        }.use {
            val fixture = Fixture()
            try { block(fixture) } finally { fixture.close() }
        }
    }

    @Test fun manualPauseSurvivesSpeechGapTrackChangeAndPlayerRelease() = fixture { f ->
        f.select("one"); f.ready()
        assertTrue(f.current.playing)
        f.loop.setPaused(true)
        f.loop.hold(); f.loop.authorize(true)
        assertFalse(f.current.playing)
        f.select("two"); f.ready()
        assertFalse(f.current.playing)
        f.loop.release()
        f.select("two"); f.ready()
        assertTrue(f.loop.manuallyPaused)
        assertFalse(f.current.playing)
        f.loop.setPaused(false)
        assertTrue(f.current.playing)
    }

    @Test fun continueWaitsForSpeechAndPausedEndSeekNeverAdvancesQueue() = fixture { f ->
        f.select("one", allowed = false); f.ready()
        f.loop.setPaused(false)
        assertFalse(f.current.playing)
        f.loop.authorize(true)
        assertTrue(f.current.playing)
        f.loop.setPaused(true)
        f.loop.seek("one", 10_000)
        f.current.completed!!.onCompletion(f.current.native)
        assertEquals(0, f.completions)
        f.loop.seek("one", 2_000)
        assertEquals(2_000, f.current.position)
        assertFalse(f.current.playing)
    }

    @Test fun staleTrackAndSelectionRevisionCannotSeekReplacementSong() = fixture { f ->
        f.select("one"); f.ready()
        val old = (f.loop.snapshot()["revision"] as Number).toLong()
        f.select("two"); f.ready()
        f.loop.seek("one", 4_000, old)
        f.loop.seek("two", 4_000, old)
        assertEquals(0, f.current.position)
        val revision = (f.loop.snapshot()["revision"] as Number).toLong()
        f.loop.seek("two", 4_000, revision)
        assertEquals(4_000, f.current.position)
    }

    @Test fun remoteTrackPassesHeadersSeeksAndCompletesWithPlatformIdentity() = fixture { f ->
        val uri = mock(Uri::class.java)
        whenever(uri.scheme).thenReturn("https")
        whenever(uri.port).thenReturn(443)
        whenever(uri.userInfo).thenReturn(null)
        whenever(uri.host).thenReturn("m701.music.126.net")
        mockStatic(Uri::class.java).use { staticUri ->
            staticUri.`when`<Uri> { Uri.parse(anyString()) }.thenReturn(uri)
            val headers = mapOf("Referer" to "https://music.163.com/")
            f.loop.updateRemote(f.context, "https://m701.music.126.net/a.mp3", "netease:111", headers, .22f, false)
            verify(f.current.native).setDataSource(eq(f.context), eq(uri), eq(headers))
            f.ready()
            assertTrue(f.current.playing)
            assertEquals("netease:111", f.loop.snapshot()["trackId"])
            f.loop.seek("netease:111", 4_000)
            assertEquals(4_000, f.current.position)
            f.loop.setPaused(true)
            f.current.completed!!.onCompletion(f.current.native)
            assertEquals(0, f.completions)
            f.loop.setPaused(false)
            f.current.completed!!.onCompletion(f.current.native)
            assertEquals(1, f.completions)
        }
    }

    @Test fun remoteTrackRejectsUnknownHostsAndNonMediaSchemes() = fixture { f ->
        val uri = mock(Uri::class.java)
        whenever(uri.scheme).thenReturn("https")
        whenever(uri.port).thenReturn(443)
        whenever(uri.userInfo).thenReturn(null)
        whenever(uri.host).thenReturn("evil.example.com")
        mockStatic(Uri::class.java).use { staticUri ->
            staticUri.`when`<Uri> { Uri.parse(anyString()) }.thenReturn(uri)
            try {
                f.loop.updateRemote(f.context, "https://evil.example.com/a.mp3", "netease:1", emptyMap(), .22f, false)
                fail("Expected invalid URL rejection")
            } catch (_: IllegalArgumentException) { }
            assertNull(f.loop.snapshot()["trackId"])
        }
    }

    @Test fun releaseRestoresOwnedTrackPositionAndOwnerResetClearsRuntimePause() = fixture { f ->
        f.select("one"); f.ready()
        f.current.position = 3_400
        f.loop.setPaused(true)
        f.loop.release()
        f.select("one"); f.ready()
        assertEquals(3_400, f.current.position)
        assertFalse(f.current.playing)
        f.loop.reset()
        f.select("one"); f.ready()
        assertEquals(0, f.current.position)
        assertFalse(f.loop.manuallyPaused)
        assertTrue(f.current.playing)
    }
}
