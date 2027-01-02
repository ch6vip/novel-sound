package com.fqapp.fqapp

import kotlinx.coroutines.*
import org.junit.Assert.*
import org.junit.Test

class FluxTurnTest {
    @Test fun queuedTurnExpeditesButWaitsForTheVisibleFrame() = runBlocking {
        var removed = 0
        var expedited = 0
        val gate = FluxTurnGate(this) { removed++ }
        val complete = gate.begin(300)
        val next = launch(start = CoroutineStart.UNDISPATCHED) { gate.advance { expedited++ } }
        assertEquals(1, expedited)
        assertFalse(next.isCompleted)
        complete()
        next.join()
        assertEquals(1, removed)
        val finishNext = gate.begin(300)
        complete() // A late draw callback cannot remove its successor.
        assertEquals(1, removed)
        finishNext()
        gate.finish()
        assertEquals(2, removed)
    }

    @Test fun missingDrawCannotBlockWarmingOrKeepAnOverlay() = runBlocking {
        var removed = 0
        val gate = FluxTurnGate(this) { removed++ }
        gate.begin(1)
        withTimeout(3000) { gate.awaitIdle() }
        assertEquals(1, removed)
        gate.begin(2000)
        withTimeout(1500) { gate.advance {} }
        assertEquals(2, removed)
    }

    @Test fun releaseSdkProtectionOnCancelFailureAndCompletion() = runBlocking {
        var pins = 0
        val warm = launch(start = CoroutineStart.UNDISPATCHED) {
            withFluxPreview(true, { pins++ }, { pins-- }) { awaitCancellation() }
        }
        assertEquals(1, pins)
        warm.cancelAndJoin()
        assertEquals(0, pins)
        assertThrows(IllegalStateException::class.java) {
            runBlocking {
                withFluxPreview(true, { pins++ }, { pins-- }) { error("render failed") }
            }
        }
        assertEquals(0, pins)
        withFluxPreview(true, { pins++ }, { pins-- }) { assertEquals(1, pins) }
        assertEquals(0, pins)
        withFluxPreview(false, { fail() }, { fail() }) { assertEquals(0, pins) }
    }
}
