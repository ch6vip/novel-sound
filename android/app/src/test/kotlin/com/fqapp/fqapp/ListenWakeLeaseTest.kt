package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class ListenWakeLeaseTest {
    private var releases = 0
    private var held = false
    private var deadline = 0L
    private val tasks = mutableListOf<Runnable>()
    private val cancelled = mutableListOf<Runnable>()
    private val lease = ListenWakeLease(
        acquire = { held = true; deadline = it },
        release = { releases++; held = false },
        schedule = { task, delay -> assertEquals(deadline, delay); tasks.add(task) },
        cancel = { cancelled.add(it) }
    )

    @Test fun loadingSegmentAndChapterTransitionsStayProtected() {
        repeat(4) {
            lease.update(true) // Intent remains true even with no active decoder.
            assertTrue(held)
            assertEquals(1_800_000L, deadline)
        }
        assertEquals(0, releases)
        assertEquals(tasks.dropLast(1), cancelled)
        tasks.dropLast(1).forEach { it.run(); assertTrue(held) }
        tasks.last().run()
        assertFalse(held)
        assertEquals(1, releases)
    }

    @Test fun pauseFailureAndCompletionReleaseAndCancelExpiry() {
        repeat(3) {
            lease.update(true)
            val task = tasks.last()
            lease.update(false)
            assertFalse(held)
            assertTrue(cancelled.contains(task))
            task.run()
            assertFalse(held)
        }
    }

    @Test fun stopDestroyAndLateTimeoutCannotReleaseReplacement() {
        lease.update(true)
        val stale = tasks.last()
        lease.clear()
        lease.clear()
        assertFalse(held)
        lease.update(true)
        stale.run()
        assertTrue(held)
        lease.clear()
        assertFalse(held)
    }

    @Test fun renewalFailureClearsOldLeaseWithoutAffectingRetry() {
        var failRenewal = false
        val renewing = ListenWakeLease(
            acquire = {
                if (failRenewal) throw IllegalStateException("renewal")
                held = true
            },
            release = { held = false },
            schedule = { task, _ -> tasks.add(task) },
            cancel = { cancelled.add(it) }
        )
        renewing.update(true)
        val first = tasks.single()
        failRenewal = true
        try {
            renewing.update(true)
            fail("must propagate renewal failure")
        } catch (_: IllegalStateException) {
            assertFalse(held)
            assertEquals(listOf(first), cancelled)
        }
        failRenewal = false
        renewing.update(true)
        first.run()
        assertTrue(held)
        renewing.clear()
        assertFalse(held)
    }

    @Test fun partialAcquisitionFailureReleasesResources() {
        val failing = ListenWakeLease(
            acquire = { held = true; throw IllegalStateException("failed") },
            release = { held = false },
            schedule = { _, _ -> fail("must not schedule") },
            cancel = {}
        )
        try {
            failing.update(true)
            fail("must propagate")
        } catch (_: IllegalStateException) {
            assertFalse(held)
        }
    }
}
