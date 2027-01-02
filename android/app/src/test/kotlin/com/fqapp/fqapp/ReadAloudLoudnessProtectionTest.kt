package com.fqapp.fqapp

import com.fqapp.fqapp.readaloud.TtsIntegratedLoudness
import com.fqapp.fqapp.readaloud.TtsLoudnessDynamics
import com.fqapp.fqapp.readaloud.TtsLoudnessPolicy
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReadAloudLoudnessProtectionTest {
    @Test fun ngGainOnlyAttenuatesAndUsesItsFullTenDecibelRange() {
        assertEquals(1f, TtsLoudnessPolicy.gain(null), 0f)
        assertEquals(1f, TtsLoudnessPolicy.gain(Double.NaN), 0f)
        assertEquals(1f, TtsLoudnessPolicy.gain(-30.0), 0f)
        assertEquals(0.31622776f, TtsLoudnessPolicy.gain(-7.6), 0.00001f)
        assertEquals(0.31622776f, TtsLoudnessPolicy.gain(3.0), 0.00001f)
    }

    @Test fun integratedLoudnessRetainsRelativeLevelAndGatesSilence() {
        fun measure(amplitude: Double): Double? {
            val meter = TtsIntegratedLoudness(24000, 1)
            repeat(24000) { frame -> meter.sample(amplitude * sin(2 * PI * 1000 * frame / 24000)) }
            return meter.integratedLufs()
        }
        assertNull(measure(0.0))
        assertEquals(20.0, measure(0.5)!! - measure(0.05)!!, 0.001)
    }

    @Test fun protectionNeverEmitsSamplesAboveNgPeakLimit() {
        val dynamics = TtsLoudnessDynamics(48000)
        repeat(48000) { frame ->
            val sample = 2f * sin(frame * 0.12f)
            val protected = dynamics.pcm(sample, dynamics.frameGain(abs(sample))).toInt()
            assertTrue(abs(protected) <= 21299)
        }
    }

    @Test fun optionalParametersKeepNeutralDefaultsAndNgBounds() {
        assertEquals(1f, finiteReadAloudParameter(null), 0f)
        assertEquals(1f, finiteReadAloudParameter(Double.NaN), 0f)
        assertEquals(0.1f, finiteReadAloudParameter(0.01), 0f)
        assertEquals(2f, finiteReadAloudParameter(8.0), 0f)
        assertNull(PlayerBuildOptions(audioOnly = true).readAloudPitch)
        assertEquals(AudioRateEngine.WSOLA, PlayerBuildOptions(audioOnly = true, rateEngine = AudioRateEngine.WSOLA).effectiveRateEngine)
        assertEquals(AudioRateEngine.BUILT_IN, PlayerBuildOptions(audioOnly = true, rateEngine = AudioRateEngine.WSOLA, readAloudPitch = 1.2f).effectiveRateEngine)
    }
}
