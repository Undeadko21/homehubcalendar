package ru.homehub.calendar

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/** Настройки приложения и кэш данных для виджета. */
class Prefs(context: Context) {
    private val sp = context.getSharedPreferences("homehub", Context.MODE_PRIVATE)

    companion object { const val VPS = "https://homehubcalendar.ru" }

    val primary get() = publicUrl?.takeIf { it == VPS } ?: server
    val cacheScope get() = java.util.UUID.nameUUIDFromBytes(
        JSONArray(listOf(primary, server, cloudUrl, cloudKey, widgetToken)).toString().toByteArray()
    ).toString()
    fun saveWidget(scope: String, json: String) {
        sp.edit().putString("cache_scope", scope).putString("widget_json", json).apply()
    }

    /** Смена подключения и постановка напоминаний не должны пересекаться. */
    fun connect(context: Context, address: String?, code: Cloud.Code? = null) = synchronized(Reminders) {
        val old = cacheScope
        val edit = sp.edit().putString("server", address)
        if (code != null || address != primary) {
            edit.putString("cloud_url", code?.url).putString("cloud_key", code?.key)
                .putString("cloud_token", code?.token).putString("public_url", code?.publicUrl)
                .putString("widget_token", code?.widgetToken)
        }
        synchronized(Outbox) {
            Outbox.file(context)
            edit.apply()
        }
        if (old != cacheScope) {
            context.getSharedPreferences("live_" + old, Context.MODE_PRIVATE).edit()
                .remove("planned").remove("event").remove("autoActive").remove("autoEnabled")
                .remove("autoQueue").remove("autoSkip").remove("autoSources").apply()
            Reminders.cancelAll(context)
            context.getSystemService(android.app.NotificationManager::class.java)?.cancelAll()
            shownReminders = emptySet()
            lastOk = 0L
            lastError = null
            Widgets.renderAll(context)
        }
    }

    var sessionLocked: Boolean
        get() = sp.getBoolean("session_locked_$cacheScope", false)
        set(value) = sp.edit().putBoolean("session_locked_$cacheScope", value).apply()

    var hidden: String?
        get() = sp.getString("hidden_$cacheScope", null)
        set(value) = sp.edit().putString("hidden_$cacheScope", value).apply()

    fun filterSnapshot(raw: String): String {
        val excluded = hidden ?: return raw
        val root = JSONObject(raw)
        root.optJSONArray("events")?.let { root.put("events", visibleEvents(it, excluded)) }
        return root.toString()
    }

    /** Адрес календаря, например http://192.168.0.188:8080 (без слеша в конце). */
    var server: String?
        get() = sp.getString("server", null)
        set(v) = sp.edit().putString("server", v).apply()

    /** Публичный адрес сервера (https, из кода подключения) и токен «только чтение» для виджетов вне дома. */
    var publicUrl: String?
        get() = sp.getString("public_url", null)
        set(v) = sp.edit().putString("public_url", v).apply()

    var widgetToken: String?
        get() = sp.getString("widget_token", null)
        set(v) = sp.edit().putString("widget_token", v).apply()

    /** Последний ответ /api/widget (JSON). */
    val widgetJson: String?
        get() {
            val state = sp.all
            return if (state["cache_scope"] == cacheScope) state["widget_json"] as? String else null
        }

    /** Когда данные виджета последний раз удалось обновить (мс). */
    var lastOk: Long
        get() = sp.getLong("last_ok", 0)
        set(v) = sp.edit().putLong("last_ok", v).apply()

    /** Текст последней ошибки обновления или null. */
    var lastError: String?
        get() = sp.getString("last_error", null)
        set(v) = sp.edit().putString("last_error", v).apply()

    /** Напоминания о поездках и делах (локальные уведомления). */
    var notifyEnabled: Boolean
        get() = sp.getBoolean("notify_enabled", false)
        set(v) = sp.edit().putBoolean("notify_enabled", v).apply()

    /** Чьи поездки напоминать (id через запятую); пусто — всех. */
    var notifyPeople: String
        get() = sp.getString("notify_people", "") ?: ""
        set(v) = sp.edit().putString("notify_people", v).apply()

    /** За сколько минут напоминать о выезде. */
    var notifyLead: Int
        get() = sp.getInt("notify_lead", 30)
        set(v) = sp.edit().putInt("notify_lead", v).apply()

    /**
     * Уже показанные напоминания (чтобы не повторять). Храним «id\tвремя показа» и вычищаем старше двух суток —
     * раньше HashSet обрезался takeLast(300) в случайном порядке и мог «забыть» свежие id.
     */
    var shownReminders: Set<String>
        get() = (sp.getStringSet("shown_reminders2", null) ?: emptySet()).map { it.substringBefore('\t') }.toSet() +
            (sp.getStringSet("shown_reminders", emptySet()) ?: emptySet())
        set(v) {
            val now = System.currentTimeMillis()
            val old = (sp.getStringSet("shown_reminders2", null) ?: emptySet())
                .associate { it.substringBefore('\t') to (it.substringAfter('\t', "").toLongOrNull() ?: now) }
            val keep = v.associateWith { old[it] ?: now }.filterValues { now - it < 2 * 86_400_000L }
            sp.edit().putStringSet("shown_reminders2", keep.map { "${it.key}\t${it.value}" }.toSet())
                .remove("shown_reminders").apply()
        }

    /** Напоминания, поставленные в будильник (чтобы снять устаревшие). */
    var scheduledReminders: Set<String>
        get() = sp.getStringSet("scheduled_reminders", emptySet()) ?: emptySet()
        set(v) = sp.edit().putStringSet("scheduled_reminders", v).apply()

    /** Облачный снимок на Яндекс.Диске: публичная ссылка и ключ шифрования (base64url). */
    var cloudUrl: String?
        get() = sp.getString("cloud_url", null)
        set(v) = sp.edit().putString("cloud_url", v).apply()

    var cloudKey: String?
        get() = sp.getString("cloud_key", null)
        set(v) = sp.edit().putString("cloud_key", v).apply()

    /** Токен записи в папку приложения на Диске (из кода подключения): для команд вне дома. */
    var cloudToken: String?
        get() = sp.getString("cloud_token", null)
        set(v) = sp.edit().putString("cloud_token", v).apply()

    /** Случайное имя этого телефона для файла команд ops-<id>.bin. */
    val deviceId: String
        get() = sp.getString("device_id", null) ?: java.util.UUID.randomUUID().toString().take(8)
            .also { sp.edit().putString("device_id", it).apply() }

    /** Модель устройства словами: «Samsung SM-X700». */
    val deviceModel: String
        get() {
            val maker = android.os.Build.MANUFACTURER.orEmpty().replaceFirstChar { it.uppercase() }
            val model = android.os.Build.MODEL.orEmpty()
            return if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model".trim()
        }

    /** Имя файла команд в облаке: код устройства + модель латиницей, чтобы в «Состоянии» было видно, чей это телефон. */
    val opsFile: String
        get() {
            val slug = deviceModel.replace(Regex("[^A-Za-z0-9]+"), "-").trim('-').take(32)
            return "ops-$deviceId" + (if (slug.isNotEmpty()) "~$slug" else "") + ".bin"
        }

    /** Старый файл ops-<код>.bin (до 2.11) уже удалён с Диска. */
    var legacyOpsRemoved: Boolean
        get() = sp.getBoolean("legacy_ops_removed", false)
        set(v) = sp.edit().putBoolean("legacy_ops_removed", v).apply()

    /** Ревизия пакета, который успешно принят облаком. */
    var outboxSentRevision: String?
        get() = sp.getString("outbox_sent_revision", null)
        set(v) = sp.edit().putString("outbox_sent_revision", v).apply()

    /** Откуда взяты последние данные: "home" или "cloud". */
    var dataSource: String
        get() = sp.getString("data_source", "home") ?: "home"
        set(v) = sp.edit().putString("data_source", v).apply()

    /** Версия, о которой уже напомнили (чтобы не спрашивать при каждом запуске). */
    var dismissedUpdate: Int
        get() = sp.getInt("dismissed_update", 0)
        set(v) = sp.edit().putInt("dismissed_update", v).apply()
}

/** Настройки одного виджета на рабочем столе (у каждого свои). */
data class WidgetCfg(
    val scale: Int = 100,       // размер текста, %
    val opacity: Int = 100,     // непрозрачность фона, %
    val days: Int = 2,          // сколько дней показывать (1–3)
    val details: Boolean = true, // кто и где под названием
    val header: Int = 0,        // 0 — по размеру виджета, 1 — всегда, 2 — скрыть
)

class WidgetPrefs(context: Context) {
    private val sp = context.getSharedPreferences("widgets", Context.MODE_PRIVATE)

    fun get(id: Int) = WidgetCfg(
        scale = sp.getInt("$id.scale", 100), opacity = sp.getInt("$id.opacity", 100),
        days = sp.getInt("$id.days", 2), details = sp.getBoolean("$id.details", true),
        header = sp.getInt("$id.header", 0),
    )

    fun put(id: Int, c: WidgetCfg) {
        sp.edit().putInt("$id.scale", c.scale).putInt("$id.opacity", c.opacity).putInt("$id.days", c.days)
            .putBoolean("$id.details", c.details).putInt("$id.header", c.header).apply()
    }

    fun remove(id: Int) {
        sp.edit().apply { listOf("scale", "opacity", "days", "details", "header").forEach { remove("$id.$it") } }.apply()
    }
}

/** Приводит ввод пользователя к адресу: «192.168.0.188» → «http://192.168.0.188:8080»; https-адрес остаётся как есть (порт 443). */
fun normalizeServer(input: String): String? {
    var s = input.trim().trimEnd('/')
    if (s.isEmpty()) return null
    if (!s.startsWith("http://") && !s.startsWith("https://")) s = "http://$s"
    val hostPart = s.substringAfter("://").substringBefore("/")
    if (s.startsWith("http://") && !hostPart.contains(":")) s = s.replaceFirst(hostPart, "$hostPart:8080")
    return s
}

internal fun visibleEvents(events: JSONArray, excluded: String?): JSONArray {
    if (excluded == null) return events
    val keys = JSONArray(excluded)
    val hidden = (0 until keys.length()).map { keys.getString(it) }.toSet()
    val result = JSONArray()
    for (i in 0 until events.length()) {
        val event = events.getJSONObject(i)
        val sources = event.optJSONArray("calendars")
        if (sources == null || sources.length() == 0 ||
            (0 until sources.length()).any { sources.optString(it) !in hidden }
        ) result.put(event)
    }
    return result
}
