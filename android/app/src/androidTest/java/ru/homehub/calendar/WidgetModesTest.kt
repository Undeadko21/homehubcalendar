package ru.homehub.calendar

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.time.OffsetDateTime

@RunWith(AndroidJUnit4::class)
class WidgetModesTest {
    @Test fun modesAreIndependentAndOldWidgetsKeepAgenda() {
        val modes = WidgetModes(InstrumentationRegistry.getInstrumentation().targetContext)
        try {
            modes.put(-101, WidgetMode.FAMILY)
            modes.put(-102, WidgetMode.SHOPPING)
            assertEquals(WidgetMode.FAMILY, modes.get(-101))
            assertEquals(WidgetMode.SHOPPING, modes.get(-102))
            modes.remove(-101)
            assertEquals(WidgetMode.AGENDA, modes.get(-101))
        } finally { modes.remove(-101); modes.remove(-102) }
    }

    @Test fun filterDatesAndMergedSources() {
        val now = OffsetDateTime.parse("2026-12-22T13:00:00+05:00")
        val data = JSONObject("""{"events":[
            {"title":"До обеда","start":"2026-12-22T10:00:00+05:00","end":"2026-12-22T11:00:00+05:00"},
            {"title":"Скрыто","all_day":true,"start":"2026-12-22","end":"2026-12-23","calendars":["a"]},
            {"title":"Школа","all_day":true,"start":"2026-12-22","end":"2026-12-23","calendars":["a","b"],"people":["child"]}
        ]}""")
        val event = upcoming(data, """["a"]""", now).single()
        assertTrue(event.belongs("child"))
        assertTrue(event.occurs(now.toLocalDate()))
        assertFalse(event.occurs(now.toLocalDate().plusDays(1)))
    }

    @Test fun tentativeLabelAndReminderAreIndependent() {
        val now = OffsetDateTime.parse("2026-12-22T13:00:00+05:00")
        val raw = JSONObject("""{"id":"x","title":"План","start":"2026-12-22T12:00:00+05:00","end":"2026-12-22T14:00:00+05:00"}""")
        val events = JSONArray().put(raw)
        val data = JSONObject().put("events", events)
        fun active() = LiveUpdates.current(events, now.toInstant().toEpochMilli(), emptySet())
        assertEquals("План", active().single().title)
        raw.put("tentative", true).put("tentative_busy", false)
        assertEquals("[?] План", upcoming(data, null, now).single().title)
        assertEquals("[?] План", active().single().title)
        raw.put("tentative", false).put("tentative_remind", false)
        assertEquals("План", upcoming(data, null, now).single().title)
        assertTrue(active().isEmpty())
    }

    @Test fun queuedPurchasesDoNotIncludeTasks() {
        val data = JSONObject("""{"lists":[
            {"name":"Покупки","items":[{"id":1,"text":"Хлеб"},{"id":2,"text":"Сыр"}]},
            {"name":"Задачи","items":[{"id":3,"text":"Помыть машину"}]}
        ]}""")
        val pending = JSONArray("""[{"type":"item_done","item_id":1,"done":true},{"type":"item_delete","item_id":2}]""")
        assertEquals(Purchase("Покупки", 1, "Хлеб", true, true), purchases(data, pending).single())
    }
}
