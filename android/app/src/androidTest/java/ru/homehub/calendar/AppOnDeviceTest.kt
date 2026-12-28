package ru.homehub.calendar

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Проверки на эмуляторе (GitHub Actions, android-device.yml, v0.21): запуск, уведомления с кнопками, разбор напоминаний.
 * Код Kotlin здесь не запускается нигде, кроме этого прогона, — поэтому проверяем то, что ломалось или легко сломать.
 */
@RunWith(AndroidJUnit4::class)
class AppOnDeviceTest {
    private val ctx: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val nm get() = ctx.getSystemService(NotificationManager::class.java)

    @Before
    fun clean() {
        if (android.os.Build.VERSION.SDK_INT >= 33) {   // выдать разрешение и дождаться (иначе уведомление молча не покажется)
            InstrumentationRegistry.getInstrumentation().uiAutomation
                .grantRuntimePermission(ctx.packageName, android.Manifest.permission.POST_NOTIFICATIONS)
        }
        nm.cancelAll()
    }

    /** Уведомления публикуются асинхронно — ждём до 5 с, а не фиксированные полсекунды. */
    private fun waitFor(id: String): android.service.notification.StatusBarNotification? {
        repeat(25) {
            nm.activeNotifications.firstOrNull { it.id == id.hashCode() }?.let { return it }
            Thread.sleep(200)
        }
        return null
    }

    @Test
    fun appStartsWithoutCrash() {
        // Первый запуск без сервера: открывается (основной или экран настройки) и не падает — падение провалит прогон.
        ActivityScenario.launch<MainActivity>(Intent(ctx, MainActivity::class.java)).use { Thread.sleep(4000) }
    }

    @Test
    fun goReminderHasRouteAndTakeButtons() {
        val p = Prefs(ctx)
        p.cloudKey = "test-key"; p.cloudToken = "test-token"   // «Всё взял» — только при настроенном облаке
        Reminders.show(ctx, "go:test", "Пора выезжать — бассейн", "Взять: очки", null, "ул. Ленина, 1", "[11,12]")
        val n = waitFor("go:test")
        assertNotNull("уведомление не показано", n)
        val titles = n!!.notification.actions.orEmpty().map { it.title.toString() }
        assertTrue("нет «Маршрут»: $titles", "Маршрут" in titles)
        assertTrue("нет «Всё взял»: $titles", "Всё взял" in titles)
    }

    @Test
    fun noTakeButtonWithoutCloud() {
        val p = Prefs(ctx)
        p.cloudKey = null; p.cloudToken = null
        Reminders.show(ctx, "ev:test2", "Бассейн — в 17:00", "Взять: очки", null, null, "[11]")
        val n = waitFor("ev:test2")
        assertNotNull(n)
        assertTrue(n!!.notification.actions.orEmpty().none { it.title.toString() == "Всё взял" })
    }

    @Test
    fun applyShowsDueReminderAndSkipsFuture() {
        val now = System.currentTimeMillis()
        fun iso(ms: Long) = java.time.OffsetDateTime.ofInstant(java.time.Instant.ofEpochMilli(ms), java.time.ZoneId.systemDefault()).toString()
        Prefs(ctx).shownReminders = emptySet()
        val items = JSONArray()
            .put(JSONObject().put("id", "chg:abc").put("kind", "event").put("people", JSONArray())
                .put("at", iso(now - 60_000)).put("start", iso(now - 60_000)).put("title", "Изменено: Бассейн").put("text", "17:00 → 18:00"))
            .put(JSONObject().put("id", "ev:later").put("kind", "event").put("people", JSONArray())
                .put("at", iso(now + 3_600_000)).put("start", iso(now + 3_600_000)).put("title", "Позже").put("text", ""))
        Reminders.apply(ctx, items)
        assertNotNull("«Изменено» не показано", waitFor("chg:abc"))
        val ids = nm.activeNotifications.map { it.id }
        assertTrue("будущее показано раньше времени", "ev:later".hashCode() !in ids)
        assertTrue("показанное не запомнено", "chg:abc" in Prefs(ctx).shownReminders)
        Reminders.apply(ctx, items)   // повторно — не дублирует
        assertEquals(1, nm.activeNotifications.count { it.id == "chg:abc".hashCode() })
    }

    @Test
    fun shellLoadsOnlyBundledResources() {
        val shell = CalendarShell(ctx.assets, Prefs.VPS)
        val html = shell.index()
        assertTrue("основной экран не упакован", "/__hh_android/assets/index-" in html)
        assertTrue("при запуске не должны загружаться внешние шрифты", "googleapis" !in html)
        val files = ctx.assets.list("calendar/assets")!!.toList()
        assertTrue(files.any { it.startsWith("CalendarView-") })
        for (file in files) {
            val url = android.net.Uri.parse(Prefs.VPS + "/__hh_android/assets/" + file)
            val response = shell.resource(url)!!
            assertEquals(200, response.statusCode)
            response.data.use { assertTrue(it.read() >= 0) }
        }
        assertEquals(null, shell.resource(android.net.Uri.parse(Prefs.VPS + "/api/config")))
        assertEquals(null, shell.resource(android.net.Uri.parse("https://example.org/__hh_android/assets/x.js")))
        assertEquals(404, shell.resource(android.net.Uri.parse(Prefs.VPS + "/__hh_android/../index.html"))!!.statusCode)
    }

    @Test
    fun coldStartWithoutServerStillShowsMainCalendar() {
        // Только локальный отказ соединения, без подключения к семейному серверу.
        val sp = ctx.getSharedPreferences("homehub", Context.MODE_PRIVATE)
        val old = sp.all
        val file = java.io.File(ctx.filesDir, "snapshot.json")
        val backup = if (file.exists()) file.readBytes() else null
        try {
            sp.edit().clear().putBoolean("widget_offered", true).putString("server", "http://127.0.0.1:1").commit()
            val today = java.time.LocalDate.now()
            val demo = """{"range_start":"${today}T00:00:00","range_end":"${today.plusDays(8)}T00:00:00",
                "generated":"${today}T08:00:00","people":[{"id":"a","name":"Демо","color":"#4070ff"}],
                "calendars":[],"events":[{"id":"demo","uid":"demo","title":"Проверка снимка",
                "start":"$today","end":"${today.plusDays(1)}","people":["a"],"all_day":true}],
                "applied":[],"lists":[]}"""
            Outbox.saveSnapshot(ctx, demo)
            ActivityScenario.launch<MainActivity>(Intent(ctx, MainActivity::class.java)).use { scenario ->
                val ready = java.util.concurrent.CountDownLatch(1)
                repeat(60) {
                    if (ready.count > 0) {
                        scenario.onActivity { activity ->
                            val content = activity.findViewById<android.view.ViewGroup>(android.R.id.content)
                            val web = (content.getChildAt(0) as android.view.ViewGroup).getChildAt(0) as android.webkit.WebView
                            web.evaluateJavascript("""document.body.innerText.includes('Календарь') &&
                                document.body.innerText.includes('Проверка снимка') &&
                                !document.body.innerText.includes('Вне дома')""") { result ->
                                if (result == "true") ready.countDown()
                            }
                        }
                        ready.await(250, java.util.concurrent.TimeUnit.MILLISECONDS)
                    }
                }
                assertEquals("без сети не отрисован основной интерфейс со снимком", 0L, ready.count)
            }
        } finally {
            if (backup == null) file.delete() else file.writeBytes(backup)
            val edit = sp.edit().clear()
            for ((k,v) in old) when (v) {
                is String -> edit.putString(k,v)
                is Boolean -> edit.putBoolean(k,v)
                is Int -> edit.putInt(k,v)
                is Long -> edit.putLong(k,v)
                is Float -> edit.putFloat(k,v)
                is Set<*> -> edit.putStringSet(k,v.filterIsInstance<String>().toSet())
            }
            edit.commit()
        }
    }

    @Test
    fun localCalendarFilterKeepsMergedAndLegacyEvents() {
        val events = JSONArray("""[{"calendars":["a"]},{"calendars":["a","b"]},{"title":"legacy"}]""")
        val visible = visibleEvents(events, """["a"]""")
        assertEquals(2, visible.length())
        assertEquals("b", visible.getJSONObject(0).getJSONArray("calendars").getString(1))
        assertEquals("legacy", visible.getJSONObject(1).getString("title"))
        assertEquals(3, visibleEvents(events, null).length())
    }

    @Test fun liveOnlyDuringVisibleEvents() {
        val events = JSONArray("""[
          {"id":"a","start":"2026-01-01T10:00:00+05:00","end":"2026-01-01T11:00:00+05:00","calendars":["a","b"]},
          {"id":"b","start":"2026-01-01T10:00:00+05:00","end":"2026-01-01T11:00:00+05:00","absent":{}}
        ]""")
        val t = java.time.Instant.parse("2026-01-01T05:00:00Z").toEpochMilli()
        assertTrue(LiveUpdates.current(events, t-1, emptySet()).isEmpty())
        assertEquals("a", LiveUpdates.current(events, t, setOf("a")).single().id)
        assertTrue(LiveUpdates.current(events, t, setOf("a","b")).isEmpty())
        assertTrue(LiveUpdates.current(events, t + 3600000, emptySet()).isEmpty())
    }

    @Test fun liveDiagnosisDistinguishesBlockedChannelAndPromotion() {
        fun message(level: Int, allowed: Boolean, eligible: Boolean, promoted: Boolean) =
            LiveUpdates.diagnosis(true, true, level, allowed, eligible, true, promoted)
        assertTrue(message(0, true, true, false).startsWith("Включите канал"))
        assertTrue(message(1, true, true, false).startsWith("Увеличьте"))
        assertTrue(message(3, false, true, false).startsWith("Проверьте разрешение"))
        assertTrue(message(3, true, false, false).startsWith("Android не принял"))
        assertTrue(message(3, true, true, false).startsWith("Таймер работает"))
        assertTrue(message(3, true, true, true).startsWith("Android включил"))
    }

    @Test fun demoTimerHasTimeoutAndStop() {
        val e = LiveUpdates.demo()
        assertTrue(LiveUpdates.start(ctx, e))
        try {
            val n = waitForLive()
            val status = LiveUpdates.status(ctx)
            assertTrue(status, status.contains("Таймер виден системе — да"))
            if (android.os.Build.VERSION.SDK_INT >= 36) {
                assertTrue(status, n.extras.getBoolean(LiveUpdates.PROMOTE))
                assertTrue(status, status.contains("Формат подходит — да"))
                assertTrue(status, !status.contains("нет данных"))
            }
            assertEquals(e.end, n.`when`)
            assertTrue(n.timeoutAfter in 1L..120000L)
            assertTrue(n.actions.any { it.title == "Остановить" })
            assertEquals("Таймер события", n.extras.getString(android.app.Notification.EXTRA_TITLE))
        } finally { LiveUpdates.stop(ctx) }
    }

    private fun waitForLive(): android.app.Notification {
        repeat(30) {
            nm.activeNotifications.firstOrNull { it.notification.channelId == LiveUpdates.CHANNEL }?.let { return it.notification }
            Thread.sleep(150)
        }
        error("Нет уведомления таймера")
    }

    @Test fun purchaseQueueDoesNotCrossCloudKeys() {
        val prefs = Prefs(ctx)
        val old = prefs.cloudKey
        try {
            prefs.cloudKey = "demo-one"
            val first = Outbox.file(ctx)
            prefs.cloudKey = "demo-two"
            assertTrue(first != Outbox.file(ctx))
            prefs.cloudKey = "demo-one"
            assertEquals(first, Outbox.file(ctx))
        } finally { prefs.cloudKey = old }
    }
}
