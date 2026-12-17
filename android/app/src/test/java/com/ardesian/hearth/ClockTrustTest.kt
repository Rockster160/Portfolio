package com.ardesian.hearth

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ClockTrustTest {
    private val dec16 = 1_797_465_600_000L

    @Test
    fun `a tablet that has never trusted a time believes its clock`() {
        assertTrue(ClockTrust.trusted(dec16, 0L))
    }

    @Test
    fun `a clock that moved on is believed`() {
        assertTrue(ClockTrust.trusted(dec16 + 3_600_000, dec16))
    }

    @Test
    fun `a network time nudge back by seconds is not a reset`() {
        assertTrue(ClockTrust.trusted(dec16 - 5_000, dec16))
    }

    @Test
    fun `a clock reading earlier than a time already seen has been reset`() {
        assertFalse(ClockTrust.trusted(dec16 - 86_400_000L * 365, dec16))
    }
}
