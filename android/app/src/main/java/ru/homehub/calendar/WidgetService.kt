package ru.homehub.calendar

import android.content.Context
import android.content.Intent
import android.appwidget.AppWidgetManager
import android.graphics.Color
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import org.json.JSONObject
import java.time.OffsetDateTime
import java.time.ZoneId

class WidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = Factory(applicationContext, intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, 0), intent.getIntExtra("col", -1), intent.getIntExtra("width", 250))
}

/** Строка списка: заголовок дня или событие. */
private sealed class Row {
    data class Day(val label: String) : Row()
    data class Columns(val cells: List<String>) : Row()
    data class Next(val event: WidgetEvent) : Row()
    data class Shop(val item: Purchase, val scope: String) : Row()
    data class Ev(val j: JSONObject) : Row()
}

private class Factory(private val context: Context, private val widgetId: Int, private val col: Int, private val width: Int) : RemoteViewsService.RemoteViewsFactory {
    private var rows: List<Row> = emptyList()
    private var cfg = WidgetCfg()

    override fun onCreate() {}
    override fun onDestroy() {}
    override fun getCount() = rows.size
    override fun getLoadingView(): RemoteViews? = null
    override fun getViewTypeCount() = 5
    override fun getItemId(position: Int) = position.toLong()
    override fun hasStableIds() = false

    override fun onDataSetChanged() {
        cfg = WidgetPrefs(context).get(widgetId)
        val prefs = Prefs(context)
        val hidden = prefs.hidden
        val mode = WidgetModes(context).get(widgetId)
        if (mode != WidgetMode.AGENDA) {
            rows = runCatching { specialRows(prefs, mode) }.getOrElse { listOf(Row.Day("Обновите календарь")) }
            return
        }
        val json = prefs.widgetJson ?: run { rows = emptyList(); return }
        val out = mutableListOf<Row>()
        val zone = ZoneId.systemDefault()
        val now = OffsetDateTime.now(zone)
        try {
            val root = JSONObject(json)
            // Ближайшие дни рождения — строкой над списком (в колонках — над левой).
            if (col <= 0) root.optJSONArray("birthdays")?.let { b ->
                val base = runCatching { OffsetDateTime.parse(root.getString("generated")).toLocalDate() }.getOrNull()
                for (item in b.objects()) {
                    val text = item.optString("text")
                    if (base != null && base != now.toLocalDate() && item.has("days")) {
                        val date = base.plusDays(item.getLong("days"))
                        if (!date.isBefore(now.toLocalDate())) out += Row.Day(
                            text.replaceAfterLast(" — ", date.format(widgetDay) + text.substringAfterLast(" (", "")
                                .let { if (it.endsWith(")")) " ($it" else "" })
                        )
                    } else out += Row.Day(text)
                }
            }
            val today = now.toLocalDate()
            val days = root.getJSONArray("days")
            // При сдвиге даты крайний день может отсутствовать в трёхдневном виджете.
            val last = days.optJSONObject(days.length() - 1)?.optString("date").orEmpty()
            val homeOffset = runCatching { OffsetDateTime.parse(root.getString("generated")).offset }.getOrNull()
            val extra = if (now.offset != homeOffset || today.plusDays(cfg.days - 1L).toString() > last) runCatching {
                Outbox.snapshot(context)?.let { JSONObject(it) }?.takeIf {
                    it.optJSONObject("widget")?.optString("generated") == root.optString("generated")
                }
            }.getOrNull() else null
            val events = localAgenda(root, hidden, now, zone, extra)
            for (i in 0 until cfg.days) {
                if (col >= 0 && i != col) continue
                val date = today.plusDays(i.toLong())
                val list = events.filter { it.occurs(date) }
                if (list.isEmpty()) continue
                if (col < 0 && i > 0) out += Row.Day(if (i == 1) "ЗАВТРА" else
                    date.dayOfWeek.getDisplayName(java.time.format.TextStyle.FULL, java.util.Locale("ru")).uppercase())
                list.forEach { out += Row.Ev(it.raw) }
            }
        } catch (_: Exception) {
        }
        // Если на сегодня ничего не осталось, первым будет «Завтра…» — это нормально.
        rows = out
    }

    private fun specialRows(prefs: Prefs, mode: WidgetMode): List<Row> {
        val scope = prefs.cacheScope
        val root = JSONObject(Outbox.snapshot(context) ?: return listOf(Row.Day("Обновите календарь")))
        if (mode == WidgetMode.SHOPPING) {
            return purchases(root, Outbox.pending(context)).groupBy { it.list }.flatMap { (name, items) ->
                listOf(Row.Day(name)) + items.map { Row.Shop(it, scope) }
            }
        }
        val generated = OffsetDateTime.parse(root.getString("generated"))
        val zone = ZoneId.systemDefault()
        val now = OffsetDateTime.now(zone)
        val today = now.toLocalDate()
        if (today > generated.toLocalDate().plusDays(7)) return listOf(Row.Day("Обновите календарь"))
        val events = upcoming(root, prefs.hidden, now, zone)
        val people = root.optJSONArray("people").objects()
        if (mode == WidgetMode.NEXT) {
            val next = events.firstOrNull { !it.allDay && !it.absent } ?: events.firstOrNull { !it.absent } ?: return emptyList()
            val target = if (next.start.isAfter(now)) next.start else next.end
            WidgetBoundaryWorker.schedule(context, target.toInstant().toEpochMilli())
            return listOf(Row.Next(next))
        }
        if (mode == WidgetMode.WEEK) return (0L..6L).map { offset ->
            val day = today.plusDays(offset)
            val dayEvents = events.filter { it.occurs(day) }
            val first = dayEvents.firstOrNull()
            val summary = when {
                first != null -> first.time() + "  " + first.title + if (dayEvents.size > 1) "   +${dayEvents.size - 1}" else ""
                day > generated.toLocalDate().plusDays(7) -> "Обновите календарь"
                else -> "Свободно"
            }
            Row.Columns(listOf(day.format(widgetDay), summary))
        }
        val dayEvents = events.filter { it.occurs(today) }
        val columns = people.map { person ->
            val mine = dayEvents.filter { it.belongs(person.getString("id")) }
            person.getString("name") + "\n" + mine.joinToString("\n\n") { it.time() + "\n" + it.title }.ifEmpty { "Свободно" }
        }.toMutableList()
        val other = dayEvents.filter { event -> people.none { event.belongs(it.getString("id")) } }
        if (other.isNotEmpty()) columns += "Общие\n" + other.joinToString("\n\n") { it.time() + "\n" + it.title }
        return columns.chunked((width / 105).coerceIn(1, 4)).map { Row.Columns(it) }
    }

    override fun getViewAt(position: Int): RemoteViews {
        return when (val row = rows.getOrNull(position)) {
            is Row.Day -> RemoteViews(context.packageName, R.layout.widget_day).apply {
                setTextViewText(R.id.d_label, row.label)
                setTextViewTextSize(R.id.d_label, TypedValue.COMPLEX_UNIT_SP, 11f * cfg.scale / 100f)
            }
            is Row.Columns -> RemoteViews(context.packageName, R.layout.widget_cells).apply {
                removeAllViews(R.id.cells)
                row.cells.forEach { text ->
                    addView(R.id.cells, RemoteViews(context.packageName, R.layout.widget_cell).apply {
                        setTextViewText(R.id.cell, text)
                        setTextViewTextSize(R.id.cell, TypedValue.COMPLEX_UNIT_SP, 13f * cfg.scale / 100f)
                    })
                }
                setOnClickFillInIntent(R.id.cells, Intent().putExtra("open", true))
            }
            is Row.Shop -> RemoteViews(context.packageName, R.layout.widget_purchase).apply {
                val item = row.item
                setTextViewText(R.id.purchase, (if (item.done) "☑  " else "☐  ") + item.title + if (item.pending) "  · …" else "")
                setTextViewTextSize(R.id.purchase, TypedValue.COMPLEX_UNIT_SP, 16f * cfg.scale / 100f)
                setOnClickFillInIntent(R.id.purchase, Intent().putExtra("item", item.id)
                    .putExtra("rowScope", row.scope).putExtra("done", !item.done))
            }
            is Row.Next -> RemoteViews(context.packageName, R.layout.widget_next).apply {
                val e = row.event
                val upcoming = e.start.toInstant().toEpochMilli() > System.currentTimeMillis()
                val target = if (upcoming) e.start else e.end
                setTextViewText(R.id.next_title, e.title)
                setTextViewTextSize(R.id.next_title, TypedValue.COMPLEX_UNIT_SP, 19f * cfg.scale / 100f)
                setTextViewText(R.id.next_time, e.start.format(widgetDay) + " · " + e.time())
                setChronometerCountDown(R.id.next_counter, true)
                setChronometer(R.id.next_counter, android.os.SystemClock.elapsedRealtime() +
                    target.toInstant().toEpochMilli() - System.currentTimeMillis(),
                    if (upcoming) "Через %s" else "До конца %s", true)
                setOnClickFillInIntent(R.id.next_root, Intent().putExtra("event", e.raw.optString("id")))
            }
            is Row.Ev -> eventView(row.j)
            null -> RemoteViews(context.packageName, R.layout.widget_day)
        }
    }

    private fun eventView(e: JSONObject): RemoteViews {
        val rv = RemoteViews(context.packageName, R.layout.widget_item)
        val allDay = e.optBoolean("all_day")
        val tentative = e.optBoolean("tentative")
        val k = cfg.scale / 100f
        val colors = e.optJSONArray("colors")
        val chip = ChipStyle.colors(context, colors?.optString(0), strong = e.optBoolean("now"))

        rv.setInt(R.id.i_fill, "setColorFilter", chip.bar)
        rv.setInt(R.id.i_fill, "setImageAlpha", if (tentative) chip.fillAlpha / 2 else chip.fillAlpha)
        rv.setImageViewResource(R.id.i_bar, if (tentative) R.drawable.chip_tentative else R.drawable.chip_bar)
        rv.setInt(R.id.i_bar, "setColorFilter", chip.bar)
        // Весь день — капсула без полосы, как у Apple.
        rv.setImageViewResource(R.id.i_fill, if (allDay) R.drawable.chip_pill else R.drawable.chip_bg)
        rv.setViewVisibility(R.id.i_bar, if (allDay) View.GONE else View.VISIBLE)

        rv.setTextViewText(R.id.i_title, e.eventLabel())
        rv.setTextColor(R.id.i_title, chip.text)
        rv.setTextViewTextSize(R.id.i_title, TypedValue.COMPLEX_UNIT_SP, 14f * k)

        val time = if (allDay) "" else ChipStyle.timeText(e.optString("time"))
        rv.setTextViewText(R.id.i_time, time)
        rv.setTextColor(R.id.i_time, chip.time)
        rv.setTextViewTextSize(R.id.i_time, TypedValue.COMPLEX_UNIT_SP, 12f * k)
        rv.setViewVisibility(R.id.i_time, if (time.isBlank()) View.GONE else View.VISIBLE)

        val sub = if (!cfg.details) "" else
            listOf(e.optString("who"), e.optString("location")).filter { it.isNotBlank() }.joinToString(" · ")
        rv.setTextViewText(R.id.i_sub, sub)
        rv.setTextColor(R.id.i_sub, chip.sub)
        rv.setTextViewTextSize(R.id.i_sub, TypedValue.COMPLEX_UNIT_SP, 11f * k)
        rv.setViewVisibility(R.id.i_sub, if (sub.isBlank()) View.GONE else View.VISIBLE)

        val note = e.optString("note")
        val issue = e.optString("issue").takeIf { it.isNotBlank() && it != "null" }
        val now = e.optBoolean("now")
        rv.setTextViewText(R.id.i_note, if (now) listOf("сейчас", note).filter { it.isNotBlank() }.joinToString("  ") else note)
        rv.setTextViewTextSize(R.id.i_note, TypedValue.COMPLEX_UNIT_SP, 11f * k)
        rv.setViewVisibility(R.id.i_note, if (note.isBlank() && !now) View.GONE else View.VISIBLE)
        rv.setTextColor(
            R.id.i_note,
            when (issue) {
                "conflict" -> context.getColor(R.color.red)
                "unassigned" -> context.getColor(R.color.warn)
                else -> if (now) context.getColor(R.color.red) else chip.sub
            },
        )
        rv.setViewVisibility(R.id.i_badge, if (issue == "conflict") View.VISIBLE else View.GONE)
        rv.setOnClickFillInIntent(R.id.item_root, Intent().putExtra("event", e.optString("id")))
        return rv
    }
}
