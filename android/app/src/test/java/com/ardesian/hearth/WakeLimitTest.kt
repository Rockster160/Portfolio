package com.ardesian.hearth

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WakeLimitTest {
    @Test
    fun givesUpOnARunOfTriesUntilTimeHasPassed() {
        val limit = WakeLimit()
        val run = (0..5).map { limit.allows(it * 2_000L, 80, true) }

        assertEquals(listOf(true, true, true, true, true, false), run)
        assertTrue(limit.allows(WakeLimit.WINDOW_MS + 1_000, 80, true))
    }

    @Test
    fun leavesABatteryAboutToRunFlatAlone() {
        val limit = WakeLimit()

        assertFalse(limit.allows(0, 10, false))
        assertTrue(limit.allows(0, 10, true))
        assertTrue(limit.allows(0, 11, false))
    }
}
