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
    @Test fun localAgendaMovesAcrossMidnightWithoutDuplicates() {
        val zone = java.time.ZoneId.of("Europe/Moscow")
        val now = OffsetDateTime.parse("2026-12-22T21:40:00+03:00")
        val meeting = JSONObject("""{"id":"a","start":"2026-12-22T23:30:00+05:00","end":"2026-12-23T00:30:00+05:00"}""")
        val day = JSONObject("""{"id":"b","all_day":true,"start":"2026-12-23","end":"2026-12-24"}""")
        val widget = JSONObject("""{"days":[{"events":[$meeting]},{"events":[$meeting,$day]}]}""")
        val local = localAgenda(widget, null, now, zone)
        val today = local.single { it.occurs(now.toLocalDate()) }
        assertEquals("21:30–22:30", today.raw.getString("time"))
        assertTrue(today.raw.getBoolean("now"))
        assertTrue(local.single { it.occurs(now.toLocalDate().plusDays(1)) }.allDay)
        val east = java.time.ZoneId.of("Asia/Tokyo")
        val shifted = upcoming(JSONObject("""{"events":[$meeting]}"""), null, now, east).single()
        assertEquals("03:30", shifted.time())
        assertEquals(23, shifted.start.dayOfMonth)
    }

    @Test fun midnightGapDoesNotExtendAllDay() {
        val zone = java.time.ZoneId.of("America/Santiago")
        val now = OffsetDateTime.parse("2026-09-05T12:00:00-04:00")
        val data = JSONObject("""{"events":[{"all_day":true,"start":"2026-09-05","end":"2026-09-06"}]}""")
        val event = upcoming(data, null, now, zone).single()
        assertTrue(event.occurs(now.toLocalDate()))
        assertFalse(event.occurs(now.toLocalDate().plusDays(1)))
    }

    @Test fun dstAndExclusiveMidnight() {
        val zone = java.time.ZoneId.of("Europe/Berlin")
        val now = OffsetDateTime.parse("2026-03-28T12:00:00+01:00")
        val data = JSONObject("""{"events":[
            {"id":"a","start":"2026-03-29T01:30:00Z","end":"2026-03-29T22:00:00Z"},
            {"id":"b","all_day":true,"start":"2026-03-29","end":"2026-03-30"}
        ]}""")
        val events = localAgenda(JSONObject(), null, now, zone, data)
        assertEquals("03:30–00:00", events.last().raw.getString("time"))
        assertEquals(23L, java.time.Duration.between(events.first().start, events.first().end).toHours())
        assertFalse(events.any { it.occurs(now.toLocalDate().plusDays(2)) })
    }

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
