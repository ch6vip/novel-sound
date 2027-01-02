package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Test
import com.fqapp.fqapp.NarrationInterruption.Action.*

/** The same policy is consumed by native TTS and buffered narration. */
class NarrationInterruptionTest {
    @Test fun smartDuckDoesNotChangePlayback() {
        val policy = NarrationInterruption(false)
        assertEquals(NONE, policy.change(-3))
        assertEquals(NONE, policy.change(1))
        assertEquals(NONE, policy.change(42))
    }

    @Test fun transientThenDuckWaitsForOneGain() {
        for (legacy in listOf(false, true)) {
            val policy = NarrationInterruption(legacy)
            assertEquals(PAUSE, policy.change(-2))
            assertEquals(NONE, policy.change(-2))
            assertEquals(NONE, policy.change(-3))
            assertEquals(RESUME, policy.change(1))
            assertEquals(NONE, policy.change(1))
            assertEquals(PAUSE, policy.change(-2))
        }
    }

    @Test fun legacyDuckPausesAndPermanentLossRetiresResume() {
        val policy = NarrationInterruption(true)
        assertEquals(PAUSE, policy.change(-3))
        assertEquals(NONE, policy.change(-3))
        assertEquals(STOP, policy.change(-1))
        assertEquals(NONE, policy.change(1))
        assertEquals(NONE, policy.change(-2))
    }
}
