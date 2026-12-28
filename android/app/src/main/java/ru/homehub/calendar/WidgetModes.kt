package ru.homehub.calendar

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.widget.Toast
import org.json.JSONArray
import org.json.JSONObject
import java.time.ZoneId
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

internal enum class WidgetMode(val title: String) {
    AGENDA("Семейный день"), NEXT("Ближайшее событие"), FAMILY("Семья сегодня"),
    SHOPPING("Покупки"), WEEK("Семь дней")
}

internal class WidgetModes(context: Context) {
    private val store = context.getSharedPreferences("widget-modes", Context.MODE_PRIVATE)
    fun get(id: Int) = WidgetMode.values().find { it.name == store.getString("$id.mode", null) } ?: WidgetMode.AGENDA
    fun put(id: Int, mode: WidgetMode) = store.edit().putString("$id.mode", mode.name).apply()
    fun remove(id: Int) = store.edit().remove("$id.mode").apply()
}

internal fun JSONArray?.objects() = (0 until (this?.length() ?: 0)).mapNotNull { this?.optJSONObject(it) }

// Метка только для вывода. Исходное название остаётся в снимке и в командах.
internal fun JSONObject.eventLabel() =
    (if (optBoolean("tentative")) "[?] " else "") + optString("title", "Событие")

internal data class WidgetEvent(
    val raw: JSONObject, val start: OffsetDateTime, val end: OffsetDateTime, private val zone: ZoneId,
) {
    val allDay = raw.optBoolean("all_day")
    val absent = raw.optJSONObject("absent") != null
    val title = raw.eventLabel() + if (absent) " · не идёт" else ""
    fun time() = if (allDay) "Весь день" else start.format(DateTimeFormatter.ofPattern("HH:mm"))
    fun occurs(day: LocalDate) = start.toLocalDate() <= day && end.isAfter(day.atStartOfDay(zone).toOffsetDateTime())
    fun belongs(id: String): Boolean {
        val people = raw.optJSONArray("people") ?: return false
        return (0 until people.length()).any { people.optString(it) == id }
    }
}

// Для событий с временем сохраняем момент, для целодневных — календарную дату.
private fun localEvent(event: JSONObject, zone: ZoneId): WidgetEvent? = runCatching {
    fun parse(key: String) = if (event.optBoolean("all_day"))
        LocalDate.parse(event.getString(key).take(10)).atStartOfDay(zone).toOffsetDateTime()
    else OffsetDateTime.parse(event.getString(key)).atZoneSameInstant(zone).toOffsetDateTime()
    WidgetEvent(event, parse("start"), parse("end"), zone)
}.getOrNull()

internal fun upcoming(root: JSONObject, hidden: String?, now: OffsetDateTime, zone: ZoneId = now.offset): List<WidgetEvent> {
    val events = root.optJSONArray("events") ?: return emptyList()
    return visibleEvents(events, hidden).objects().mapNotNull { localEvent(it, zone) }
        .filter { it.end.isAfter(now) }.sortedBy { it.start.toInstant() }
}

private val clockFormat = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT)

internal fun localAgenda(
    root: JSONObject, hidden: String?, now: OffsetDateTime, zone: ZoneId, extra: JSONObject? = null,
): List<WidgetEvent> {
    // Сервер раскладывает одну встречу по нескольким дням в домашнем поясе.
    val rows = root.optJSONArray("days").objects().flatMap { day ->
        visibleEvents(day.getJSONArray("events"), hidden).objects()
    }
    val people = root.optJSONObject("people")
    val missing = extra?.let { upcoming(it, hidden, now, zone) }.orEmpty()
    val detailed = rows.mapNotNull { localEvent(it, zone) }
    return (detailed + missing).distinctBy {
        Triple(it.raw.optString("id", it.title), it.start, it.end)
    }.filter { it.end.isAfter(now) }.sortedWith(
        compareByDescending<WidgetEvent> { it.allDay }.thenBy { it.start.toInstant() }
    ).onEach { event ->
        val raw = event.raw
        if (!event.allDay) {
            raw.put("time", event.start.format(clockFormat) + "–" + event.end.format(clockFormat))
            raw.put("now", !event.start.isAfter(now))
        }
        if (!raw.has("who")) {
            val ids = raw.optJSONArray("people") ?: JSONArray()
            val persons = (0 until ids.length()).mapNotNull { people?.optJSONObject(ids.optString(it)) }
            raw.put("who", persons.joinToString(", ") { it.optString("name") })
            raw.put("colors", JSONArray(listOfNotNull(raw.optString("color").takeIf { it.startsWith("#") })
                .ifEmpty { persons.map { it.optString("color") } }))
            raw.put("issue", raw.opt("escort_issue"))
            raw.put("note", raw.optJSONObject("absent")?.optString("note", "не идёт").orEmpty())
        }
    }
}

internal val widgetDay = DateTimeFormatter.ofPattern("EEE, d MMM", Locale("ru"))

internal data class Purchase(val list: String, val id: Int, val title: String, val done: Boolean, val pending: Boolean)
internal fun purchases(snapshot: JSONObject, pending: JSONArray): List<Purchase> {
    val updates = pending.objects().filter { it.optString("type") in setOf("item_done", "item_delete") }
        .associateBy { it.optInt("item_id") }
    return snapshot.optJSONArray("lists").objects().flatMap { list ->
        val name = list.optString("name")
        if (!name.contains("покуп", true) && !name.contains("магазин", true)) return@flatMap emptyList()
        list.optJSONArray("items").objects().mapNotNull { item ->
            val id = item.optInt("id")
            val op = updates[id]
            if (id <= 0 || op?.optString("type") == "item_delete") null
            else Purchase(name, id, item.optString("text"), op?.optBoolean("done") ?: item.optBoolean("done"), op != null)
        }.sortedBy { it.done }
    }
}

/** Принимаем только явные PendingIntent виджета. Повторный клик по старой строке не меняет состояние повторно. */
class WidgetShoppingReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val prefs = Prefs(context)
        val id = intent.getIntExtra("widget", -1)
        if (id !in Widgets.ids(context) || WidgetModes(context).get(id) != WidgetMode.SHOPPING) return
        val result = goAsync()
        Thread {
            try {
                synchronized(Reminders) {
                    if (prefs.cacheScope != intent.getStringExtra("scope") || prefs.cacheScope != intent.getStringExtra("rowScope")) return@synchronized
                    if (prefs.cloudToken.isNullOrBlank() || prefs.cloudKey.isNullOrBlank()) {
                        android.os.Handler(context.mainLooper).post {
                            Toast.makeText(context, "Для отметок подключите облако в календаре", Toast.LENGTH_LONG).show()
                        }
                        return@synchronized
                    }
                    synchronized(Outbox) queue@{
                        val snapshot = Outbox.snapshot(context) ?: return@queue
                        val itemId = intent.getIntExtra("item", -1)
                        val done = intent.getBooleanExtra("done", false)
                        val current = purchases(JSONObject(snapshot), Outbox.pending(context)).find { it.id == itemId }
                        if (current != null && current.done != done) {
                            Outbox.add(context, JSONObject().put("type", "item_done").put("item_id", itemId).put("done", done))
                        }
                    }
                }
                Widgets.renderAll(context)
            } catch (_: Exception) {
                android.os.Handler(context.mainLooper).post {
                    Toast.makeText(context, "Не удалось обновить покупки", Toast.LENGTH_SHORT).show()
                }
            } finally { result.finish() }
        }.start()
    }
}
