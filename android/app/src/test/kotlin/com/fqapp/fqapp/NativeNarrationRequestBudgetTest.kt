package com.fqapp.fqapp

import org.junit.Assert.*
import org.junit.Test

class NativeNarrationRequestBudgetTest {
    @Test fun parallelRequestsShareTheSourceWindowAndResetAfterItsDeadline() {
        var time = 10L
        val budget = NativeNarrationRequestBudget { time }
        assertEquals(0L, budget.delay("a", 2, 100))
        assertEquals(0L, budget.delay("a", 2, 100))
        assertEquals(100L, budget.delay("a", 2, 100))
        assertEquals(0L, budget.delay("b", 2, 100))
        time = 90
        assertEquals(20L, budget.delay("a", 2, 100))
        time = 110
        assertEquals(0L, budget.delay("a", 2, 100))
    }

    @Test fun cancellationNeverStartsARequestAfterWaiting() {
        val budget = NativeNarrationRequestBudget { 0L }
        assertEquals(0L, budget.delay("a", 1, 1000))
        assertThrows(java.util.concurrent.CancellationException::class.java) {
            budget.await("a", 1, 1000) { true }
        }
    }
}
