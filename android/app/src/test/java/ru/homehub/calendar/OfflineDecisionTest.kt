package ru.homehub.calendar

import org.junit.Assert.assertEquals
import org.junit.Test

class OfflineDecisionTest {
    @Test fun zoneChangesDayOnlyForTimedEvents() {
        val zone = java.time.ZoneId.of("Europe/Berlin")
        assertEquals("2026-03-28 22:30", offlineTime("2026-03-29T02:30:00+05:00", zone))
        assertEquals("2026-03-29", offlineTime("2026-03-29", zone))
    }

    @Test fun queueNameDoesNotUseRawServerValue() {
        val key = offlineFileKey("../../secret")
        assertEquals(true, key.matches(Regex("[a-f0-9]{64}")))
        assertEquals(false, key == offlineFileKey("other"))
    }

    @Test fun onlyConfirmedDeliveryRemovesCommand() {
        assertEquals(OfflineDecision.DONE, offlineDecision(200, true, false))
        assertEquals(OfflineDecision.ACCEPTED, offlineDecision(200, true, true))
        assertEquals(OfflineDecision.RETRY, offlineDecision(200, true, null))
        assertEquals(OfflineDecision.RETRY, offlineDecision(200, false, false))
    }

    @Test fun retryAfterNetworkFailureAndLoginButNotConflict() {
        for (code in listOf(0, 401, 429, 502))
            assertEquals(OfflineDecision.RETRY, offlineDecision(code, false, null))
        for (code in listOf(403, 409, 422))
            assertEquals(OfflineDecision.BLOCKED, offlineDecision(code, false, null))
    }
}
