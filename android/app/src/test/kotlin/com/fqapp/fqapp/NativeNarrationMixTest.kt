package com.fqapp.fqapp

import org.junit.Assert.*
import org.junit.Test

class NativeNarrationMixTest {
    private class Layer(
        val failure: () -> Unit,
        val completed: ((String) -> Unit)?,
    ) : NativeNarrationMix.Layer {
        var key: String? = null
        var source: String? = null
        var gain = 0f
        var repeating = false
        var resets = 0
        var updates = 0
        var holds = 0
        var reject = false
        override var playing = false
        override fun builtIn(key: String, volume: Float) {
            if (reject) throw IllegalStateException("Unavailable auxiliary audio")
            updates++
            this.key = key
            source = null
            gain = volume
            playing = volume > 0f
        }
        override fun local(track: NativeNarrationMixTrack, volume: Float, repeat: Boolean) {
            if (reject) throw IllegalArgumentException("Unregistered local source")
            updates++
            key = track.id
            source = track.path
            gain = volume
            repeating = repeat
            playing = true
        }
        override fun hold() { holds++; playing = false }
        override fun reset() { resets++; playing = false; key = null; source = null }
        fun end(id: String = key.orEmpty()) { playing = false; completed?.invoke(id) }
    }

    private class Fixture {
        lateinit var music: Layer
        lateinit var effect: Layer
        val indices = mutableListOf<Int>()
        val mix = NativeNarrationMix(
            { allowed, failed, completed ->
                Layer(failed, completed).also {
                    if ("rain" in allowed) effect = it else music = it
                }
            }, randomIndex = { 0 }, onIndexChanged = { indices += it },
        )
        val queue = listOf(
            NativeNarrationMixTrack("/owned/one.m4a", "one"),
            NativeNarrationMixTrack("/owned/two.m4a", "two"),
            NativeNarrationMixTrack("content://authorized/tree/three", "three"),
        )
        fun local(index: Int = 0, mode: String = "list") = NativeNarrationMixSettings(
            localEnabled = true, localIndex = index, localQueue = queue,
            musicMode = mode, effect = "rain",
        )
    }

    @Test fun layersWaitForRealSpeechAndHoldAcrossPreparationPauseAndFocusLoss() {
        val f = Fixture()
        f.mix.configure(NativeNarrationMixSettings(score = "dawn", effect = "rain"))
        assertNull(f.music.key)
        assertFalse(f.music.playing)
        assertFalse(f.effect.playing)
        f.mix.updatePlayback(true)
        assertEquals("dawn", f.music.key)
        assertEquals("rain", f.effect.key)
        val resets = f.music.resets
        repeat(3) {
            f.mix.updatePlayback(false)
            assertFalse(f.music.playing)
            assertFalse(f.effect.playing)
            assertEquals("dawn", f.music.key)
            f.mix.updatePlayback(true)
            assertTrue(f.music.playing)
            assertTrue(f.effect.playing)
        }
        assertEquals(resets, f.music.resets)
    }

    @Test fun listQueueAdvancesAndUnrelatedSettingsKeepTheLiveIndex() {
        val f = Fixture()
        val initial = f.local()
        f.mix.configure(initial)
        f.mix.updatePlayback(true)
        assertEquals("one", f.mix.snapshot()["mixTrackId"])
        f.music.end()
        assertEquals(listOf(1), f.indices)
        assertEquals("two", f.music.key)
        val effective = f.mix.configure(initial.copy(musicVolume = .4f, effect = "surf"))
        assertEquals(1, effective.localIndex)
        assertEquals(1, f.mix.snapshot()["mixIndex"])
        assertEquals("two", f.mix.snapshot()["mixTrackId"])
        assertEquals(.4f, f.music.gain, .0001f)
        assertEquals("surf", f.effect.key)
        assertEquals("two", f.music.key)
        val acknowledged = f.mix.configure(effective.copy(effectVolume = .3f))
        assertEquals(1, acknowledged.localIndex)
        f.music.end()
        assertEquals("three", f.music.key)
        f.music.end()
        assertEquals("one", f.music.key)
        assertEquals(listOf(1, 2, 0), f.indices)
    }

    @Test fun singleRepeatAndShuffleNeverSelectAnUnexpectedIndex() {
        val f = Fixture()
        f.mix.configure(f.local(index = 1, mode = "one"))
        f.mix.updatePlayback(true)
        assertTrue(f.music.repeating)
        f.music.end()
        assertEquals("two", f.music.key)
        assertEquals(1, f.mix.snapshot()["mixIndex"])
        f.mix.configure(f.mix.settings.copy(musicMode = "shuffle"))
        assertFalse(f.music.repeating)
        f.music.end()
        assertEquals(0, f.mix.snapshot()["mixIndex"])
        f.music.end()
        assertEquals(1, f.mix.snapshot()["mixIndex"])
    }

    @Test fun unsupportedQueueItemStopsMusicWithoutSkippingItOrDroppingAmbience() {
        val f = Fixture()
        f.mix.configure(f.local().copy(
            score = "dawn", localQueue = listOf(f.queue.first(), NativeNarrationMixTrack(), f.queue.last()),
        ))
        f.mix.updatePlayback(true)
        f.music.end()
        assertEquals(1, f.mix.snapshot()["mixIndex"])
        assertNull(f.mix.snapshot()["mixTrackId"])
        assertEquals(true, f.mix.snapshot()["mixError"])
        assertEquals(false, f.mix.snapshot()["mixMusicPlaying"])
        assertEquals(true, f.mix.snapshot()["mixEffectPlaying"])
        assertNull(f.music.key)
        f.mix.updatePlayback(true)
        assertNull(f.music.key)
        assertEquals(listOf(1), f.indices)
    }

    @Test fun invalidIndexAndEmptyQueueNeverFallbackToBuiltInMusic() {
        for (index in listOf(-1, 1000)) {
            val f = Fixture()
            f.mix.configure(f.local(index).copy(score = "night"))
            f.mix.updatePlayback(true)
            assertEquals(index, f.mix.settings.localIndex)
            assertNull(f.mix.snapshot()["mixIndex"])
            assertNull(f.music.key)
            assertEquals(true, f.mix.snapshot()["mixError"])
            assertTrue(f.effect.playing)
        }
        val f = Fixture()
        f.mix.configure(f.local().copy(localQueue = emptyList(), score = "mist"))
        f.mix.updatePlayback(true)
        assertNull(f.music.key)
        assertTrue(f.effect.playing)
        assertEquals(true, f.mix.snapshot()["mixError"])
    }

    @Test fun sleepFadeScalesBothVolumesAndClearingTheTimerRestoresThem() {
        val f = Fixture()
        f.mix.configure(f.local().copy(musicVolume = .4f, effectVolume = .2f))
        f.mix.updatePlayback(true, 15_000)
        assertEquals(.2f, f.music.gain, .0001f)
        assertEquals(.1f, f.effect.gain, .0001f)
        f.mix.updatePlayback(true, 60_000)
        assertEquals(.4f, f.music.gain, .0001f)
        assertEquals(.2f, f.effect.gain, .0001f)
        f.mix.updatePlayback(true)
        assertEquals(.4f, f.music.gain, .0001f)
        f.mix.hold()
        assertFalse(f.music.playing)
        assertFalse(f.effect.playing)
        f.mix.updatePlayback(true, 3_000)
        assertEquals(.04f, f.music.gain, .0001f)
        assertEquals(.02f, f.effect.gain, .0001f)
    }

    @Test fun auxiliaryFailuresAreContainedToTheFailedLayer() {
        val f = Fixture()
        f.music.reject = true
        f.mix.configure(f.local())
        f.mix.updatePlayback(true)
        assertNull(f.music.key)
        assertNull(f.mix.snapshot()["mixTrackId"])
        assertTrue(f.effect.playing)
        assertEquals(true, f.mix.snapshot()["mixError"])
        f.music.reject = false
        f.mix.configure(f.mix.settings.copy(musicVolume = .3f))
        assertTrue(f.music.playing)
        assertEquals(false, f.mix.snapshot()["mixError"])
        f.effect.failure()
        assertTrue(f.music.playing)
        assertFalse(f.effect.playing)
        assertEquals(true, f.mix.snapshot()["mixError"])
    }

    @Test fun unchangedTicksDoNotRevalidateSourcesOrUpdateEitherPlayer() {
        val f = Fixture()
        f.mix.configure(f.local())
        f.mix.updatePlayback(true)
        val updates = f.music.updates to f.effect.updates
        repeat(100) { f.mix.updatePlayback(true) }
        assertEquals(updates, f.music.updates to f.effect.updates)
        f.mix.updatePlayback(true, 15_000)
        val fading = f.music.updates to f.effect.updates
        repeat(100) { f.mix.updatePlayback(true, 15_000) }
        assertEquals(fading, f.music.updates to f.effect.updates)
        f.mix.hold()
        val holds = f.music.holds to f.effect.holds
        repeat(100) { f.mix.updatePlayback(false, 15_000) }
        assertEquals(holds, f.music.holds to f.effect.holds)
        f.mix.updatePlayback(true, 15_000)
        assertTrue(f.music.playing)
        assertTrue(f.effect.playing)
    }

    @Test fun explicitlyReapplyingIdenticalSettingsRetriesFailedLayers() {
        val f = Fixture()
        val value = f.local()
        f.mix.configure(value)
        f.music.reject = true
        f.effect.reject = true
        f.mix.updatePlayback(true)
        assertEquals(true, f.mix.snapshot()["mixError"])
        assertFalse(f.music.playing)
        assertFalse(f.effect.playing)
        f.music.reject = false
        f.effect.reject = false
        f.mix.updatePlayback(true)
        assertFalse(f.music.playing)
        assertFalse(f.effect.playing)
        f.mix.configure(value)
        assertTrue(f.music.playing)
        assertTrue(f.effect.playing)
        assertEquals(false, f.mix.snapshot()["mixError"])
        assertEquals("one", f.mix.snapshot()["mixTrackId"])
    }

    @Test fun pausedStaleAndClosedCompletionCallbacksCannotAdvanceTheQueue() {
        val f = Fixture()
        f.mix.configure(f.local())
        f.mix.updatePlayback(true)
        f.music.end("previous-track")
        assertTrue(f.indices.isEmpty())
        f.mix.hold()
        f.music.end("one")
        assertTrue(f.indices.isEmpty())
        f.mix.updatePlayback(true)
        f.mix.close()
        val resets = f.music.resets
        f.music.end("one")
        f.mix.configure(f.local(2))
        f.mix.updatePlayback(true)
        f.mix.close()
        assertTrue(f.indices.isEmpty())
        assertEquals(resets, f.music.resets)
        assertNull(f.mix.snapshot()["mixTrackId"])
        assertFalse(f.music.playing)
        assertFalse(f.effect.playing)
    }
}
