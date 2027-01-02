package com.fqapp.fqapp

import org.junit.Assert.*
import org.junit.Test

class NativeNarrationFlacReadGateTest {
    @Test fun emptyOrIncompleteFramesCannotTriggerNonblockingRefills() {
        val gate = NativeNarrationFlacReadGate()
        repeat(100) { assertFalse(gate.take()) }
    }

    @Test fun everyDeferredRefillRequiresANewCompleteFrame() {
        val gate = NativeNarrationFlacReadGate()
        repeat(100) {
            gate.frameOutput()
            assertTrue(gate.take())
            // With no next frame emitted, the next read must block normally.
            assertFalse(gate.take())
            assertFalse(gate.take())
        }
    }

    @Test fun multipleFramesDoNotAccumulateUnboundedRefillCredits() {
        val gate = NativeNarrationFlacReadGate()
        repeat(100) { gate.frameOutput() }
        assertTrue(gate.take())
        assertFalse(gate.take())
    }
}
