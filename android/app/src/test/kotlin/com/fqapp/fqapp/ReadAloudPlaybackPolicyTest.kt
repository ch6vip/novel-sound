package com.fqapp.fqapp

import com.fqapp.fqapp.readaloud.ReadAloudPlaybackPolicy
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ReadAloudPlaybackPolicyTest {
    @After fun clean() {
        ReadAloudPlaybackPolicy.owner?.let { ReadAloudPlaybackPolicy.clear(it) }
    }

    @Test fun wakeSettingOnlyChangesTheNarrationOwnersLease() {
        ReadAloudPlaybackPolicy.update("tts", false, false)
        assertFalse(ReadAloudPlaybackPolicy.shouldHoldWake("tts"))
        assertTrue(ReadAloudPlaybackPolicy.shouldHoldWake("recording"))
        ReadAloudPlaybackPolicy.update("tts", false, true)
        assertTrue(ReadAloudPlaybackPolicy.shouldHoldWake("tts"))
    }

    @Test fun staleOwnerCannotClearAnotherSessionsPolicy() {
        ReadAloudPlaybackPolicy.update("new", true, false)
        ReadAloudPlaybackPolicy.clear("old")
        assertTrue(ReadAloudPlaybackPolicy.ignoreAudioFocus)
        assertFalse(ReadAloudPlaybackPolicy.shouldHoldWake("new"))
        ReadAloudPlaybackPolicy.clear("new")
        assertFalse(ReadAloudPlaybackPolicy.ignoreAudioFocus)
        assertTrue(ReadAloudPlaybackPolicy.shouldHoldWake("new"))
    }
}
