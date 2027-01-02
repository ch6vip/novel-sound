package com.fqapp.fqapp

import androidx.media3.common.C
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ListeningFocusTest {
    @Test fun media3DucksOrdinaryListeningUnlessPauseIsRequested() {
        val player = PlayerBuildOptions(audioOnly = true)
        assertTrue(player.media3HandlesFocus)
        assertFalse(player.serviceOwnsWakeLease)
        assertEquals(C.AUDIO_CONTENT_TYPE_MUSIC, player.audioContentType(false))
        assertEquals(C.AUDIO_CONTENT_TYPE_SPEECH, player.audioContentType(true))
    }

    @Test fun servicePlaybackNeverCompetesWithItsOwnFocusOrWakeLease() {
        val player = PlayerBuildOptions.forNarrationService("book", ThoughtAudioProcessor(1f, false))
        assertEquals("book", player.narrationOwner)
        assertTrue(player.audioOnly)
        assertFalse(player.media3HandlesFocus)
        assertTrue(player.serviceOwnsWakeLease)
        assertEquals(C.AUDIO_CONTENT_TYPE_SPEECH, player.audioContentType(false))
    }

    @Test fun sessionOwnedNarrationClipsKeepSpeechAttributes() {
        val clip = PlayerBuildOptions(audioOnly = true, narrationOwner = "reader")
        assertEquals(C.AUDIO_CONTENT_TYPE_SPEECH, clip.audioContentType(false))
        assertEquals(C.AUDIO_CONTENT_TYPE_SPEECH, clip.audioContentType(true))
    }
}
