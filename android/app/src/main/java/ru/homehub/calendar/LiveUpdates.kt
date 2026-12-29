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

internal object LiveUpdates {
    const val CHANNEL = "live_events"
    private const val ID = 0x48484c
    private const val TEST = "test"
    // Официальный Notification.EXTRA_REQUEST_PROMOTED_ONGOING, доступный при compileSdk 35 через extras.
    const val PROMOTE = "android.requestPromotedOngoing"
    fun prefs(c: Context) = c.getSharedPreferences("live_" + Prefs(c).cacheScope, Context.MODE_PRIVATE)

    fun current(events: JSONArray, now: Long, excluded: Set<String>) =
        LivePlan.events(JSONObject().put("events", events), now, excluded, emptySet())
            .filter { it.begin <= now }.sortedBy { it.end }

    fun active(c: Context, root: JSONObject): List<LiveEvent> {
        val now = System.currentTimeMillis()
        return LivePlan.list(c, root, now).filter { it.begin <= now }.sortedBy { it.end }
    }

    fun stop(c: Context) {
        c.getSystemService(NotificationManager::class.java).cancel(ID)
        prefs(c).edit().remove("event").remove("autoActive").apply()
    }

    // Не возобновляем вручную закрытый таймер. Уведомление живёт до конца события.
    fun reconcile(c: Context, root: JSONObject): Unit = synchronized(Reminders) {
        if (Prefs(c).sessionLocked) return LivePlan.clear(c)
        val saved = prefs(c)
        if (!saved.contains("event") && LivePlan.selected(c).isEmpty() &&
            !LivePlan.enabled(c) && LivePlan.automatic(c).isEmpty()) return
        val events = LivePlan.list(c, root)
        val key = saved.getString("event", null)
        if (key != null && key != TEST) {
            val n = c.getSystemService(NotificationManager::class.java).activeNotifications
                .firstOrNull { it.id == ID }?.notification
            val e = events.find { it.key == key }
            val automatic = saved.getBoolean("autoActive", false)
            if (n == null || e == null || (automatic && !LivePlan.eligible(c, e))) stop(c)
            else if (saved.getString("signature", null) != e.signature ||
                n.extras.getString(Notification.EXTRA_TITLE) != label(c, e)) {
                if (!start(c, e, automatic)) stop(c)
            }
        }
        LivePlan.reconcile(c, events)
    }

    private fun label(c: Context, event: LiveEvent) =
        if (prefs(c).getBoolean("private", true)) "Таймер события" else event.title

    fun start(c: Context, event: LiveEvent, automatic: Boolean = false): Boolean = synchronized(Reminders) {
        if (Prefs(c).sessionLocked) return false
        val duration = event.end - System.currentTimeMillis()
        if (duration <= 0) return false
        val nm = c.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Живые уведомления", NotificationManager.IMPORTANCE_DEFAULT))
        if (!nm.areNotificationsEnabled() || nm.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE) return false
        val open = PendingIntent.getActivity(c, ID, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val key = if (event.id == TEST) TEST else event.key
        val stop = PendingIntent.getBroadcast(c, ID, Intent(c, StopLiveReceiver::class.java)
            .setData(android.net.Uri.parse("homehub://stop/${Prefs(c).cacheScope}/$key")), PendingIntent.FLAG_IMMUTABLE)
        val time = Instant.ofEpochMilli(event.end).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern("HH:mm"))
        val builder = Notification.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_notify).setContentTitle(label(c, event))
            .setContentText(when {
                event.id == TEST -> "Проверка Magic Capsule"
                event.departure -> "Выезд в $time"
                event.warning.isNotEmpty() -> "До $time · ${event.warning}"
                else -> "До $time"
            })
            .setContentIntent(open).setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(true).setOngoing(true).setWhen(event.end)
            .setShowWhen(true).setUsesChronometer(true).setChronometerCountDown(true)
            .setTimeoutAfter(duration).setDeleteIntent(stop)
            .addAction(Notification.Action.Builder(null, "Календарь", open).build())
        if (event.id != TEST && !event.trip) builder.addAction(JoinActivity.action(c, event))
        builder.addAction(Notification.Action.Builder(null, "Остановить", stop).build())
        if (Build.VERSION.SDK_INT >= 36) builder.addExtras(Bundle().apply { putBoolean(PROMOTE, true) })
        // Первые сборки API 36 требуют цветной стиль, новые его исключают.
        // Выбираем вариант до отправки по проверке самой ОС. Публикуем ровно один таймер.
        var timer = builder.build()
        if (Build.VERSION.SDK_INT >= 36 && flag(timer, "hasPromotableCharacteristics") == false) {
            val alternate = Notification.Builder.recoverBuilder(c, timer.clone()).setColorized(true).build()
            if (flag(alternate, "hasPromotableCharacteristics") == true) timer = alternate
        }
        try { nm.notify(ID, timer) } catch (_: SecurityException) { return false }
        if (key in LivePlan.selected(c)) LivePlan.remove(c, key)
        val queued = LivePlan.automatic(c)
        prefs(c).edit().putBoolean("autoActive", automatic).putString("event", key)
            .putString("signature", event.signature).apply {
                if (key in queued) putStringSet("autoQueue", queued - key)
            }.apply()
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
    override fun onReceive(context: Context, intent: Intent) {
        val uri = intent.data ?: return
        if (uri.pathSegments.firstOrNull() == Prefs(context).cacheScope &&
            uri.lastPathSegment == LiveUpdates.prefs(context).getString("event", null)) LiveUpdates.stop(context)
    }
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
        if (connection == Prefs(this).cacheScope) LivePlan.restore(this)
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

    private fun configureAuto(root: JSONObject) {
        val hidden = JSONArray(Prefs(this).hidden ?: "[]")
        val disabled = excluded + (0 until hidden.length()).map { hidden.getString(it) }
        val calendars = root.optJSONArray("calendars").objects().filter {
            it.optString("key").isNotBlank() && it.optString("key") !in disabled
        }
        val chosen = saved.getStringSet("autoSources", emptySet()).orEmpty().toMutableSet()
        val names = calendars.map { it.optString("name", "Календарь") }.toTypedArray()
        val selected = BooleanArray(names.size) { calendars[it].getString("key") in chosen }
        val dialog = AlertDialog.Builder(this).setTitle("Календари для автозапуска")
        if (names.isEmpty()) dialog.setMessage("Нет доступных календарей. Проверьте фильтры и обновите расписание.")
        else dialog.setMultiChoiceItems(names, selected) { _, i, checked ->
            val key = calendars[i].getString("key")
            if (checked) chosen.add(key) else chosen.remove(key)
        }
        dialog.setNegativeButton("Отмена", null)
            .setPositiveButton("Сохранить") { _, _ ->
                if (connection != Prefs(this).cacheScope || Prefs(this).sessionLocked) return@setPositiveButton finish()
                val keys = chosen.intersect(calendars.map { it.getString("key") }.toSet())
                synchronized(Reminders) {
                    saved.edit().putStringSet("autoSources", keys).putBoolean("autoEnabled", keys.isNotEmpty()).apply()
                    LivePlan.restore(this)
                }
                render()
            }.show()
    }

    private fun autoSection(root: JSONObject) {
        val enabled = LivePlan.enabled(this)
        text("Автозапуск Magic Capsule", 19f)
        text("Выберите календари один раз. Встречи от 5 минут будут запускать таймер в момент начала. Предварительные отметки, поездки и события на весь день пропускаются.")
        val sources = saved.getStringSet("autoSources", emptySet()).orEmpty()
        if (sources.isNotEmpty()) body.addView(Switch(this).apply {
            text = "Автозапуск по календарям"
            isChecked = enabled
            minHeight = dp(48)
            setOnCheckedChangeListener { _, checked ->
                synchronized(Reminders) {
                    if (connection != Prefs(this@LiveActivity).cacheScope || Prefs(this@LiveActivity).sessionLocked)
                        return@setOnCheckedChangeListener finish()
                    saved.edit().putBoolean("autoEnabled", checked).apply()
                    LivePlan.restore(this@LiveActivity)
                }
                body.post { render() }
            }
        })
        button(if (sources.isEmpty()) "Выбрать календари" else "Изменить выбор (" + sources.size + ")") {
            configureAuto(root)
        }
        if (enabled) {
            val names = root.optJSONArray("calendars").objects().filter { it.optString("key") in sources }
                .map { it.optString("name") }
            if (names.isNotEmpty()) text(names.joinToString(" · "))
            val queue = LivePlan.automatic(this)
            val next = LivePlan.list(this, root).filter { it.key in queue }.minByOrNull { it.begin }
            val whenNext = next?.let { Instant.ofEpochMilli(it.begin).atZone(ZoneId.systemDefault())
                .format(DateTimeFormatter.ofPattern("dd.MM HH:mm")) }
            text(if (whenNext == null) "В сохранённом расписании нет подходящих встреч."
                else "Следующий запуск · $whenNext")
            if (!LivePlan.exact(this)) text("Без точных будильников Android может задержать старт.")
        }
    }

    private fun render() {
        if (connection != Prefs(this).cacheScope || Prefs(this).sessionLocked) {
            Toast.makeText(this, "Войдите в календарь", Toast.LENGTH_SHORT).show()
            return finish()
        }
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
        autoSection(root)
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
                LiveUpdates.status(this) + "\nАвтозапуск — " +
                (if (LivePlan.enabled(this)) "вкл" else "выкл") +
                " · в расписании " + LivePlan.automatic(this).size +
                " · точные будильники " + (if (LivePlan.exact(this)) "да" else "нет")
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
        val now = System.currentTimeMillis()
        val planned = LivePlan.selected(this) + LivePlan.automatic(this)
        val upcoming = LivePlan.list(this, root, now).filter { it.begin > now &&
            (it.begin <= now + 86400000L || it.key in planned) }.sortedBy { it.begin }
        if (upcoming.isNotEmpty()) {
            text("В ближайшие сутки", 19f)
            text("Выберите встречу для автозапуска. Новый таймер заменит предыдущий. Для поездки отсчёт до выезда начнётся сразу.")
            if (!LivePlan.exact(this)) button("Разрешить точные будильники") {
                runCatching { startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                    android.net.Uri.parse("package:$packageName"))) }.onFailure { settings() }
            }
            upcoming.forEach { e ->
                val time = Instant.ofEpochMilli(e.begin).atZone(ZoneId.systemDefault())
                    .format(DateTimeFormatter.ofPattern("dd.MM HH:mm"))
                val action = when {
                    e.key in planned -> "Отменить автозапуск"
                    e.departure -> "До выезда"
                    else -> "К началу"
                }
                button("$action · $time · ${e.title}") {
                    if (e.key in planned) LivePlan.skip(this, e.key) else LivePlan.select(this, e.key)
                    render()
                }
            }
        }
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
                    Outbox.snapshot(this@LiveActivity)?.let { LiveUpdates.reconcile(this@LiveActivity, JSONObject(it)) }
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
