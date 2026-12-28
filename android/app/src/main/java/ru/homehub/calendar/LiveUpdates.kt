package ru.homehub.calendar

import android.app.*
import android.content.*
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.widget.*
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

internal data class LiveEvent(val id: String, val title: String, val end: Long)

internal object LiveUpdates {
    const val CHANNEL = "live_events"
    private const val ID = 0x48484c
    private const val TEST = "test"
    // Официальный Notification.EXTRA_REQUEST_PROMOTED_ONGOING, доступный при compileSdk 35 через extras.
    const val PROMOTE = "android.requestPromotedOngoing"
    fun prefs(c: Context) = c.getSharedPreferences("live_" + Prefs(c).cacheScope, Context.MODE_PRIVATE)

    fun current(events: JSONArray, now: Long, excluded: Set<String>): List<LiveEvent> {
        val visible = visibleEvents(events, JSONArray(excluded).toString())
        return (0 until visible.length()).mapNotNull { i ->
            val e = visible.getJSONObject(i)
            if (!e.optBoolean("tentative_remind", true)) return@mapNotNull null
            if (e.optBoolean("all_day") || e.optJSONObject("absent") != null || e.optString("id").isBlank()) return@mapNotNull null
            val start = runCatching { Instant.parse(e.getString("start")).toEpochMilli() }.getOrNull()
            val end = runCatching { Instant.parse(e.getString("end")).toEpochMilli() }.getOrNull()
            if (start == null || end == null || now < start || now >= end) null
            else LiveEvent(e.getString("id"), e.eventLabel(), end)
        }.sortedBy { it.end }
    }

    fun active(c: Context, root: JSONObject): List<LiveEvent> {
        val events = root.optJSONArray("events") ?: return emptyList()
        val hidden = JSONArray(Prefs(c).hidden ?: "[]")
        val excluded = prefs(c).getStringSet("excluded", emptySet()).orEmpty() +
            (0 until hidden.length()).map { hidden.getString(it) }
        return current(events, System.currentTimeMillis(), excluded)
    }

    fun stop(c: Context) {
        c.getSystemService(NotificationManager::class.java).cancel(ID)
        prefs(c).edit().remove("event").apply()
    }

    // Не возобновляем вручную закрытый таймер. Уведомление живёт до конца события.
    fun reconcile(c: Context, root: JSONObject) {
        val key = prefs(c).getString("event", null) ?: return
        if (key == TEST) return
        val nm = c.getSystemService(NotificationManager::class.java)
        val n = nm.activeNotifications.firstOrNull { it.id == ID }?.notification
        val e = active(c, root).firstOrNull { it.id == key }
        if (n == null || e == null || n.`when` != e.end ||
            n.extras.getString(Notification.EXTRA_TITLE) != label(c, e)) stop(c)
    }

    private fun label(c: Context, event: LiveEvent) =
        if (prefs(c).getBoolean("private", true)) "Таймер события" else event.title

    fun start(c: Context, event: LiveEvent): Boolean {
        val duration = event.end - System.currentTimeMillis()
        if (duration <= 0) return false
        val nm = c.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Живые уведомления", NotificationManager.IMPORTANCE_DEFAULT))
        if (!nm.areNotificationsEnabled() || nm.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE) return false
        val open = PendingIntent.getActivity(c, ID, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getBroadcast(c, ID, Intent(c, StopLiveReceiver::class.java), PendingIntent.FLAG_IMMUTABLE)
        val time = Instant.ofEpochMilli(event.end).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern("HH:mm"))
        val builder = Notification.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_notify).setContentTitle(label(c, event))
            .setContentText(if (event.id == TEST) "Проверка Magic Capsule" else "До $time")
            .setContentIntent(open).setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(true).setOngoing(true).setWhen(event.end)
            .setShowWhen(true).setUsesChronometer(true).setChronometerCountDown(true)
            .setTimeoutAfter(duration).setDeleteIntent(stop)
            .addAction(Notification.Action.Builder(null, "Календарь", open).build())
            .addAction(Notification.Action.Builder(null, "Остановить", stop).build())
        if (Build.VERSION.SDK_INT >= 36) builder.addExtras(Bundle().apply { putBoolean(PROMOTE, true) })
        // Первые сборки API 36 требуют цветной стиль, новые его исключают.
        // Выбираем вариант до отправки по проверке самой ОС. Публикуем ровно один таймер.
        var timer = builder.build()
        if (Build.VERSION.SDK_INT >= 36 && flag(timer, "hasPromotableCharacteristics") == false) {
            val alternate = Notification.Builder.recoverBuilder(c, timer.clone()).setColorized(true).build()
            if (flag(alternate, "hasPromotableCharacteristics") == true) timer = alternate
        }
        try { nm.notify(ID, timer) } catch (_: SecurityException) { return false }
        prefs(c).edit().putString("event", event.id).apply()
        return true
    }

    // Публичные методы API 36. Проект собирается с compileSdk 35.
    private fun flag(target: Any, method: String): Boolean? = runCatching {
        target.javaClass.getMethod(method).invoke(target) as Boolean
    }.getOrNull()

    fun status(c: Context): String {
        val nm = c.getSystemService(NotificationManager::class.java)
        val channel = nm.getNotificationChannel(CHANNEL)
        val n = nm.activeNotifications.firstOrNull { it.id == ID }?.notification
        val modern = Build.VERSION.SDK_INT >= 36
        val allowed = if (modern) flag(nm, "canPostPromotedNotifications") else null
        val eligible = if (modern && n != null) flag(n, "hasPromotableCharacteristics") else null
        return diagnosis(modern, nm.areNotificationsEnabled(), channel?.importance,
            allowed, eligible, n != null, modern && n != null && (n.flags and 0x00040000) != 0)
    }

    internal fun diagnosis(modern: Boolean, enabled: Boolean, importance: Int?,
        allowed: Boolean?, eligible: Boolean?, active: Boolean, promoted: Boolean): String {
        fun answer(v: Boolean?) = when (v) { true -> "да"; false -> "нет"; null -> "нет данных" }
        val advice = when {
            !enabled -> "Разрешите уведомления приложения."
            importance == NotificationManager.IMPORTANCE_NONE -> "Включите канал «Живые уведомления»."
            !modern -> "До Android 16 таймер работает как обычное уведомление."
            promoted -> "Android включил Live Update. Сверните календарь и проверьте область камеры. Вид капсулы зависит от оболочки."
            importance == NotificationManager.IMPORTANCE_MIN -> "Увеличьте важность канала «Живые уведомления»."
            allowed == false -> "Проверьте разрешение Live Updates и повторите тест. На некоторых устройствах эта функция недоступна."
            !active -> "Активного таймера нет. Запустите проверку на две минуты."
            eligible == false -> "Android не принял формат таймера для Live Update."
            else -> "Таймер работает как обычное уведомление. Android не включил Live Update."
        }
        return buildString {
            appendLine(advice)
            appendLine("Уведомления разрешены — ${answer(enabled)}")
            appendLine("Канал — " + when (importance) {
                null -> "ещё не создан"
                NotificationManager.IMPORTANCE_NONE -> "отключён"
                NotificationManager.IMPORTANCE_MIN -> "минимальная важность"
                else -> "включён"
            })
            append("Таймер виден системе — ${answer(active)}")
            if (modern) {
                append("\nLive Updates разрешены — ${answer(allowed)}")
                if (active) {
                    append("\nФормат подходит — ${answer(eligible)}")
                    append("\nСтатус Live Update — ${answer(promoted)}")
                }
            }
        }
    }

    fun demo() = LiveEvent(TEST, "Проверка таймера", System.currentTimeMillis() + 120000)
}

class StopLiveReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = LiveUpdates.stop(context)
}

class LiveActivity : Activity() {
    private lateinit var body: LinearLayout
    private val saved by lazy { LiveUpdates.prefs(this) }
    private val connection by lazy { Prefs(this).cacheScope }
    private val excluded by lazy { saved.getStringSet("excluded", emptySet()).orEmpty().toMutableSet() }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        connection
        body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(12), dp(20), dp(28))
        }
        setContentView(ScrollView(this).apply { addView(body) })
        findViewById<android.view.View>(android.R.id.content).padForSystemBars()
    }

    override fun onResume() {
        super.onResume()
        render()
    }

    private fun text(label: String, size: Float = 16f) = TextView(this).apply {
        text = label
        textSize = size
        setTextColor(getColor(if (size > 16) R.color.ink else R.color.ink2))
        setPadding(0, dp(12), 0, dp(6))
        body.addView(this)
    }

    private fun button(label: String, action: () -> Unit) {
        body.addView(Button(this).apply {
            text = label
            isAllCaps = false
            setOnClickListener { if (connection == Prefs(this@LiveActivity).cacheScope) action() else finish() }
        })
    }

    private fun start(event: LiveEvent) {
        if (LiveUpdates.start(this, event)) {
            Toast.makeText(this, "Таймер запущен. Проверьте уведомления и капсулу.", Toast.LENGTH_SHORT).show()
            render()
        } else {
            render()
            Toast.makeText(this, "Таймер не запущен. Проверьте разрешения и время встречи.", Toast.LENGTH_LONG).show()
        }
    }

    private fun render() {
        if (connection != Prefs(this).cacheScope) return finish()
        body.removeAllViews()
        text("Живые уведомления", 24f)
        text("Запустите отсчёт до конца встречи или поездки. Одновременно работает один таймер. Показ в капсуле зависит от системы.")
        if (!Reminders.notificationsAllowed(this)) {
            button("Разрешить уведомления") {
                if (Build.VERSION.SDK_INT >= 33 && !saved.getBoolean("asked", false)) {
                    saved.edit().putBoolean("asked", true).apply()
                    requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 81)
                } else settings()
            }
        }
        val root = Outbox.snapshot(this)?.let { JSONObject(it) } ?: JSONObject()
        val events = LiveUpdates.active(this, root)
        text("Сейчас", 19f)
        if (events.isEmpty()) text("Нет текущих событий в выбранных календарях.")
        events.forEach { event ->
            val until = Instant.ofEpochMilli(event.end).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern("HH:mm"))
            button("${event.title} · до $until") {
                val fresh = Outbox.snapshot(this)?.let { LiveUpdates.active(this, JSONObject(it)) }
                if (fresh?.contains(event) == true) start(event) else render()
            }
        }
        button("Проверить Magic Capsule · 2 мин") { start(LiveUpdates.demo()) }
        val status = text(LiveUpdates.status(this))
        val refresh = object : Runnable {
            override fun run() {
                if (!status.isAttachedToWindow || isFinishing || isDestroyed) return
                status.text = LiveUpdates.status(this@LiveActivity)
                if (hasWindowFocus() && saved.contains("event")) status.postDelayed(this, 3000)
            }
        }
        status.postDelayed(refresh, 800)
        if (Build.VERSION.SDK_INT >= 36) {
            button("Разрешение Live Updates") {
                settings("android.settings.APP_NOTIFICATION_PROMOTION_SETTINGS")
            }
        }
        if (getSystemService(NotificationManager::class.java).getNotificationChannel(LiveUpdates.CHANNEL) != null) {
            button("Настройки канала таймера") { settings(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS) }
        }
        button("Скопировать результат проверки") {
            val report = "HomeHub ${BuildConfig.VERSION_NAME} · Android ${Build.VERSION.RELEASE}\n" +
                LiveUpdates.status(this)
            getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("HomeHub", report))
            Toast.makeText(this, "Результат скопирован", Toast.LENGTH_SHORT).show()
        }
        button("Остановить таймер") { LiveUpdates.stop(this); render() }
        body.addView(Switch(this).apply {
            text = "Скрывать название в уведомлении"
            minHeight = dp(52)
            isChecked = saved.getBoolean("private", true)
            setOnCheckedChangeListener { _, value ->
                saved.edit().putBoolean("private", value).apply()
                LiveUpdates.stop(this@LiveActivity)
                status.text = LiveUpdates.status(this@LiveActivity)
            }
        })
        text("Календари для таймера", 19f)
        val calendars = root.optJSONArray("calendars") ?: JSONArray()
        if (calendars.length() == 0) text("Обновите сводку календаря для выбора источников.")
        for (i in 0 until calendars.length()) {
            val item = calendars.getJSONObject(i)
            val key = item.getString("key")
            body.addView(CheckBox(this).apply {
                text = item.getString("name")
                minHeight = dp(48)
                isChecked = key !in excluded
                setOnCheckedChangeListener { _, checked ->
                    if (checked) excluded.remove(key) else excluded.add(key)
                    saved.edit().putStringSet("excluded", excluded.toSet()).apply()
                    LiveUpdates.reconcile(this@LiveActivity, root)
                    body.post { render() }
                }
            })
        }
        button("Настройки уведомлений Android") { settings() }
        button("Готово") { finish() }
    }

    private fun settings(action: String = Settings.ACTION_APP_NOTIFICATION_SETTINGS) {
        val intent = Intent(action).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        if (action == Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
            intent.putExtra(Settings.EXTRA_CHANNEL_ID, LiveUpdates.CHANNEL)
        try {
            startActivity(intent)
        } catch (_: ActivityNotFoundException) {
            fallback(action)
        } catch (_: SecurityException) {
            fallback(action)
        }
    }

    private fun fallback(action: String) {
        Toast.makeText(this, "Система не открыла отдельную настройку", Toast.LENGTH_LONG).show()
        if (action != Settings.ACTION_APP_NOTIFICATION_SETTINGS) settings()
    }
}
