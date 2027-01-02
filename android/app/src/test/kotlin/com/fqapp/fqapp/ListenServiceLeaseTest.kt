package com.fqapp.fqapp

import org.junit.Assert.*
import org.junit.Test

class ListenServiceLeaseTest {
    @Test fun fastRefreshRequiresLiveOwnerAndRevision() {
        val lease = ListenServiceLease()
        val old = lease.request("a", 1)
        assertNull(lease.match("b", old.serial))
        assertEquals(old, lease.match("a", old.serial))
        val next = lease.request("a", 2)
        assertNull(lease.match("a", old.serial))
        assertEquals(next, lease.match("a", next.serial))
        assertTrue(lease.retire(next))
        assertNull(lease.match("a", next.serial))
        val stale = lease.request("a", 2)
        assertNull(lease.match("a", stale.serial))
    }

    @Test fun taskRemovalThenDestroyOnlyRetiresOnce() {
        val lease = ListenServiceLease()
        val token = lease.request("a", 1)
        assertTrue(lease.retire(token))
        assertFalse(lease.retire(token))
        assertTrue(lease.isRetired(token))
    }

    @Test fun replacementRejectsOldDestroyAndQueuedStopEvenForSameOwner() {
        for (owner in listOf("a", "b")) {
            val lease = ListenServiceLease()
            val old = lease.request("a", 1)
            assertTrue(lease.retire(old))
            val replacement = lease.request(owner, 2)
            assertFalse(lease.isRetired(old))
            assertFalse(lease.retire(old))
            assertEquals(replacement, lease.current)
        }
    }

    @Test fun progressRefreshCannotInvalidateServiceExit() {
        val lease = ListenServiceLease()
        val applied = lease.request("a", 1)
        val pendingRefresh = lease.request("a", 1)
        assertEquals(applied, pendingRefresh)
        assertTrue(lease.retire(applied))
        assertEquals(applied, lease.request("a", 1))
        assertNull(lease.current)
        assertTrue(lease.isRetired(applied))
    }

    @Test fun intentionalNotificationRemovalDoesNotEndPlayback() {
        val lease = ListenServiceLease()
        val token = lease.request("a", 1)
        assertTrue(lease.clear("a"))
        assertFalse(lease.retire(token))
        assertFalse(lease.isRetired(token))
    }

    @Test fun oldOwnerCannotRemoveReplacementService() {
        val lease = ListenServiceLease()
        val token = lease.request("b", 2)
        assertFalse(lease.clear("a"))
        assertEquals(token, lease.current)
    }

    @Test fun cancellingStartupForPauseDoesNotRetireService() {
        val lease = ListenServiceLease()
        val gate = ForegroundStartGate({ _, _ -> }, {})
        val token = lease.request("a", 1)
        gate.begin("a") {}
        gate.clear("a")
        assertTrue(lease.retire(token))
        assertTrue(lease.isRetired(token))
    }
}
