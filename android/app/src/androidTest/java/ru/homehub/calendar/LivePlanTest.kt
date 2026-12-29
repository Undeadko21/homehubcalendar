package ru.homehub.calendar

import android.app.NotificationManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.time.Instant

@RunWith(AndroidJUnit4::class)
class LivePlanTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private fun row(id: String, start: Long, end: Long) = JSONObject()
        .put("id", id).put("title", "Тест").put("people", JSONArray().put("a"))
        .put("start", Instant.ofEpochMilli(start)).put("end", Instant.ofEpochMilli(end))
    private fun snapshot(vararg rows: JSONObject) = JSONObject().put("events", JSONArray(rows.toList()))

    @Test fun calendarRulesApplyToEachVisibleSource() {
        val event = row("one", 10000, 310000).put("calendars", JSONArray().put("a").put("b"))
            .put("tentative_calendars", JSONArray().put("a"))
        fun eligible(hidden: Set<String> = emptySet()) =
            LivePlan.events(snapshot(event), 0, hidden, emptySet()).singleOrNull()?.autoSources.orEmpty()
        assertEquals(setOf("b"), eligible())
        assertTrue(eligible(setOf("b")).isEmpty())
        event.put("end", Instant.ofEpochMilli(309999))
        assertTrue(eligible().isEmpty())
        event.put("end", Instant.ofEpochMilli(310000)).put("tentative", true)
        assertTrue(eligible().isEmpty())
        event.put("tentative", false).put("cancelled", true)
        assertTrue(eligible().isEmpty())
        event.put("cancelled", false).put("all_day", true)
        assertTrue(eligible().isEmpty())
    }

    @Test fun calendarLaunchesOnceWithoutManualSelection() {
        if (android.os.Build.VERSION.SDK_INT >= 33)
            InstrumentationRegistry.getInstrumentation().uiAutomation.grantRuntimePermission(
                context.packageName, android.Manifest.permission.POST_NOTIFICATIONS)
        val old = Outbox.snapshot(context)
        val prefs = LiveUpdates.prefs(context)
        val now = System.currentTimeMillis()
        fun meeting(id: String, delta: Long, cal: String = "work") =
            row(id, now + delta, now + delta + 300000).put("calendars", JSONArray().put(cal))
        val data = snapshot(meeting("other", 1000, "family"), meeting("first", 4500),
            meeting("second", 600000), meeting("cancel", 900000))
        val events = LivePlan.list(context, data)
        val first = events.single { it.id == "first" }.key
        val second = events.single { it.id == "second" }.key
        val cancel = events.single { it.id == "cancel" }.key
        try {
            LivePlan.clear(context)
            Outbox.saveSnapshot(context, data.toString())
            LiveUpdates.reconcile(context, data)
            assertTrue(LivePlan.automatic(context).isEmpty())
            prefs.edit().putBoolean("autoEnabled", true).putStringSet("autoSources", setOf("work")).apply()
            LivePlan.restore(context)
            assertEquals(setOf(first, second, cancel), LivePlan.automatic(context))
            LivePlan.skip(context, cancel)
            LiveUpdates.reconcile(context, snapshot())
            LiveUpdates.reconcile(context, data)
            assertEquals(setOf(first, second), LivePlan.automatic(context))
            assertTrue(LivePlan.selected(context).isEmpty())
            if (!LivePlan.exact(context)) {
                Thread.sleep(4700)
                LivePlan.restore(context)
            }
            for (i in 0..60) {
                if (prefs.getString("event", null) == first) break
                Thread.sleep(150)
            }
            assertEquals(first, prefs.getString("event", null))
            assertTrue(prefs.getBoolean("autoActive", false))
            assertEquals(setOf(second), LivePlan.automatic(context))
            LiveUpdates.stop(context)
            LiveUpdates.reconcile(context, data)
            assertFalse(prefs.contains("event"))
            // Ручное открытие и остановка до запоздавшего сигнала не возвращают таймер.
            prefs.edit().putStringSet("autoQueue", setOf(first, second)).apply()
            assertTrue(LiveUpdates.start(context, events.single { it.key == first }))
            LiveUpdates.stop(context)
            LiveUpdates.reconcile(context, data)
            assertFalse(prefs.contains("event"))
            prefs.edit().putBoolean("autoEnabled", false).apply()
            LivePlan.restore(context)
            assertTrue(LivePlan.automatic(context).isEmpty())
        } finally {
            LivePlan.clear(context)
            if (old != null) Outbox.saveSnapshot(context, old) else context.deleteFile("snapshot.json")
        }
    }

    @Test fun meetingLinks() {
        fun link(url: String) = JoinActivity.meeting(JSONObject().put("description", "Ссылка $url"))
        assertEquals("Teams", link("https://teams.microsoft.com/l/meetup-join/test")?.first)
        assertEquals("Zoom", link("https://eu.zoom.us/j/123?pwd=test")?.first)
        assertEquals("Google Meet", link("https://meet.google.com/aaa-bbbb-ccc")?.first)
        assertNull(link("https://badzoom.us/j/123"))
        assertNull(link("https://zoom.us@host.invalid/j/123"))
        assertNull(link("http://meet.google.com/test"))
    }

    @Test fun gapsAndDeparture() {
        val first = row("abc:1", 10000, 300000)
        val next = row("second", 600000, 900000)
        val go = JSONObject().put("id", "go:abc:1:dropoff:date").put("start", "date")
            .put("at", Instant.ofEpochMilli(9000)).put("people", JSONArray().put("a"))
        val data = snapshot(first, next).put("reminders", JSONArray().put(go))
        fun read() = LivePlan.events(data, 0, emptySet(), setOf("a"))
        assertEquals("Перерыв всего 5 мин", read().first().warning)
        assertEquals(9000L, read().single { it.departure }.end)
        assertFalse(LivePlan.events(data, 9000, emptySet(), emptySet()).any { it.departure })
        next.put("start", first.getString("start"))
        assertEquals("Встречи пересекаются", read().first().warning)
        next.put("people", JSONArray().put("b"))
        assertEquals("", read().first().warning)
        first.put("tentative_remind", false)
        assertEquals(1, read().size)
    }

    @Test fun reminderStartsOnlySelectedTimerAndCancellationStopsIt() {
        if (android.os.Build.VERSION.SDK_INT >= 33)
            InstrumentationRegistry.getInstrumentation().uiAutomation.grantRuntimePermission(
                context.packageName, android.Manifest.permission.POST_NOTIFICATIONS)
        val old = Outbox.snapshot(context)
        val prefs = Prefs(context)
        val wasEnabled = prefs.notifyEnabled
        val start = System.currentTimeMillis() + 4000
        val event = row("test:planned", start, start + 60000)
        val data = snapshot(event)
        val key = LivePlan.list(context, data).single().key
        val nm = context.getSystemService(NotificationManager::class.java)
        fun timer() = nm.activeNotifications.firstOrNull { it.notification.channelId == LiveUpdates.CHANNEL }
        fun waitUntil(condition: () -> Boolean) {
            repeat(60) { if (condition()) return; Thread.sleep(150) }
            assertTrue(condition())
        }
        try {
            prefs.notifyEnabled = true
            Outbox.saveSnapshot(context, data.toString())
            LiveUpdates.stop(context)
            val id = "event:test:planned:${event.getString("start")}:5"
            Reminders.show(context, id, "Тест", "Встреча")
            waitUntil { nm.activeNotifications.any { it.id == id.hashCode() } }
            val action = nm.activeNotifications.single { it.id == id.hashCode() }.notification.actions.first()
            nm.cancel(id.hashCode())
            assertEquals("К началу", action.title)
            action.actionIntent.send()
            waitUntil { key in LivePlan.selected(context) }
            assertNull(timer())
            if (!LivePlan.exact(context)) {
                Thread.sleep(4200)
                LiveUpdates.reconcile(context, data)
            }
            waitUntil { timer() != null }
            assertFalse(key in LivePlan.selected(context))
            assertTrue(timer()!!.notification.actions.any { it.title == "Подключиться" })
            LiveUpdates.reconcile(context, snapshot())
            waitUntil { timer() == null }
        } finally {
            LivePlan.remove(context, key)
            LiveUpdates.stop(context)
            prefs.notifyEnabled = wasEnabled
            if (old != null) Outbox.saveSnapshot(context, old)
            else context.deleteFile("snapshot.json")
        }
    }
}
