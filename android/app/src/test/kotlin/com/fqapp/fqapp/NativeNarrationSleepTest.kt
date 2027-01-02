package com.fqapp.fqapp

import org.junit.Assert.*
import org.junit.Test

class NativeNarrationSleepTest {
    @Test fun readinessDelayDoesNotExtendDeadline() {
        var now = 100L
        val sleep = NativeNarrationSleep { now }
        val requestedDeadline = now + 1000
        now += 400
        sleep.restore(requestedDeadline, -1)
        assertEquals(600L, sleep.remainingMs)
        assertFalse(sleep.consumeIfDue())
        now = requestedDeadline
        assertTrue(sleep.consumeIfDue())
        assertFalse(sleep.consumeIfDue())
    }

    @Test fun deadlineExpiredBeforeInstallPreventsAutoplay() {
        val sleep = NativeNarrationSleep { 2000L }
        sleep.restore(1000, -1)
        assertEquals(0L, sleep.remainingMs)
        assertTrue(sleep.consumeIfDue(0))
    }

    @Test fun zeroRemainingIsExpiredButNegativeDisablesTimer() {
        val sleep = NativeNarrationSleep { 100L }
        sleep.set(0, -1)
        assertTrue(sleep.consumeIfDue())
        sleep.set(-1, -1)
        assertFalse(sleep.consumeIfDue())
    }

    @Test fun absoluteChapterTargetSurvivesRestoreAndFiresOnce() {
        val sleep = NativeNarrationSleep { 100L }
        sleep.restore(null, 3)
        assertFalse(sleep.consumeIfDue(2))
        assertEquals(3, sleep.chapter)
        assertTrue(sleep.consumeIfDue(3))
        assertEquals(-1, sleep.chapter)
        assertFalse(sleep.consumeIfDue(4))
    }

    @Test fun completionClearsAnUnreachableChapterTarget() {
        val sleep = NativeNarrationSleep { 100L }
        sleep.set(-1, 10)
        sleep.completed()
        assertEquals(-1, sleep.chapter)
        assertFalse(sleep.consumeIfDue(10))
    }
}
