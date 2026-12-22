package ru.homehub.calendar

import android.content.Intent
import android.app.NotificationManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SnoozeTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    @Test fun optionsAndCancellation() {
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            InstrumentationRegistry.getInstrumentation().uiAutomation
                .grantRuntimePermission(context.packageName, android.Manifest.permission.POST_NOTIFICATIONS)
        }
        val prefs = Prefs(context)
        val old = prefs.notifyEnabled
        val state = context.getSharedPreferences("snooze", 0)
        val id = "test:snooze"
        val nm = context.getSystemService(NotificationManager::class.java)
        try {
            prefs.notifyEnabled = true
            val intent = Intent().putExtra("id", id).putExtra("scope", prefs.cacheScope)
                .putExtra("generation", state.getInt("generation", 0))
            assertEquals(listOf(5, 15, 30), Snooze.minutes)
            assertFalse(Snooze.postpone(context, intent, 0))
            assertFalse(Snooze.valid(context, Intent(intent).putExtra("scope", "old")))
            Reminders.show(context, id, "Событие", "Тест")
            for (i in 0..100) {
                if (nm.activeNotifications.any { it.id == id.hashCode() }) break
                Thread.sleep(50)
            }
            val actions = nm.activeNotifications.single { it.id == id.hashCode() }.notification.actions
            assertTrue(actions.any { it.title == "Отложить" })
            assertTrue(actions.size <= 3)
            assertTrue(Snooze.postpone(context, intent, 5))
            assertTrue(state.contains("alarm:$id"))
            Reminders.cancelAll(context)
            assertFalse(state.contains("alarm:$id"))
            assertFalse(Snooze.valid(context, intent))
        } finally {
            nm.cancel(id.hashCode())
            prefs.notifyEnabled = old
            Snooze.cancelAll(context)
        }
    }
}
