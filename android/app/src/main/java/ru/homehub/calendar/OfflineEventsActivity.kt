package ru.homehub.calendar

import android.app.Activity
import android.app.AlertDialog
import android.os.Bundle
import android.view.View
import android.widget.*
import org.json.JSONArray
import org.json.JSONObject
import java.time.*
import java.time.format.DateTimeFormatter

/** Единственный вход из WebView открывает нативный экран. JS не управляет записью. */
class OfflineEventsActivity : Activity() {
    private lateinit var scope: String
    private lateinit var root: LinearLayout
    private var last = ""
    private val poll = object : Runnable {
        override fun run() {
            if (Prefs(this@OfflineEventsActivity).let { it.cacheScope != scope || it.sessionLocked }) { finish(); return }
            render()
            root.postDelayed(this, 2500)
        }
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    private fun column() = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(8), dp(16), dp(8))
    }
    private fun label(value: String, size: Int = 15) = TextView(this).apply {
        text = value
        textSize = size.toFloat()
        setTextColor(getColor(if (size < 15) R.color.ink2 else R.color.ink))
        setPadding(0, dp(7), 0, dp(7))
    }
    private fun action(value: String, click: () -> Unit) = Button(this).apply {
        text = value
        isAllCaps = false
        setOnClickListener { click() }
    }
    private fun message(value: String) = Toast.makeText(this, value, Toast.LENGTH_LONG).show()
    private fun JSONArray?.objects(): List<JSONObject> = if (this == null) emptyList() else List(length()) { getJSONObject(it) }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        scope = Prefs(this).cacheScope
        root = column()
        setContentView(ScrollView(this).apply { addView(root); padForSystemBars() })
        OfflineEvents.schedule(this)
    }

    override fun onResume() { super.onResume(); poll.run() }
    override fun onPause() { root.removeCallbacks(poll); super.onPause() }

    private fun render() {
        try {
            val snapshot = Outbox.snapshot(this)?.let { JSONObject(Prefs(this).filterSnapshot(it)) }
            val family = snapshot?.optString("offline_scope").orEmpty()
            val rows = if (family.isBlank()) emptyList() else OfflineEvents.entries(this, family)
            val hidden = JSONArray(Prefs(this).hidden ?: "[]")
            val excluded = (0 until hidden.length()).map { hidden.getString(it) }.toSet()
            val key = rows.toString() + snapshot?.toString() + excluded + ZoneId.systemDefault().id
            if (last == key) return
            root.removeAllViews()
            root.addView(action("‹  К календарю") { finish() })
            root.addView(label("Офлайн-события", 25))
            root.addView(label("Изменения отправятся при подключении к серверу. После подтверждения сервером они исчезнут из очереди.", 14))
            root.addView(action("Обновить и повторить отправку") {
                Widgets.refreshNow(this)
                OfflineEvents.schedule(this, true)
                message("Запрошена синхронизация")
            })
            val calendars = snapshot?.optJSONArray("calendars").objects().filter {
                it.optBoolean("writable") && it.optString("key") !in excluded
            }
            root.addView(label("Очередь · " + rows.size, 19))
            for (row in rows) {
                val op = row.getJSONObject("op")
                val kind = when (op.getString("action")) { "create" -> "Создать"; "update" -> "Изменить"; else -> "Удалить" }
                val panel = column().apply { setBackgroundColor(getColor(R.color.bg_grouped)) }
                panel.addView(label(kind + " · " + row.getString("title"), 16))
                if (op.has("start")) panel.addView(label(offlineTime(op.optString("start")) +
                    " — " + offlineTime(op.optString("end")), 14))
                panel.addView(label(row.getString("status")))
                if (row.optBoolean("blocked")) {
                    if (op.getString("action") != "delete" && family == op.getString("offline_scope") && calendars.isNotEmpty()) {
                        panel.addView(action("Создать копию…") {
                            editor(snapshot!!, calendars, op, op.getString("id"))
                        })
                    }
                    panel.addView(action("Оставить данные сервера") {
                        confirm("Отказаться от локального изменения?") {
                            OfflineEvents.discard(this, scope, family, op.getString("id"))
                            OfflineEvents.schedule(this, true)
                        }
                    })
                }
                root.addView(panel)
            }
            if (snapshot == null || family.isBlank()) {
                root.addView(label("Подключитесь к календарю и обновите данные для офлайн-записи."))
            } else if (calendars.isEmpty()) {
                root.addView(label("Нет календарей для записи."))
            } else {
                root.addView(action("+ Новое событие") { editor(snapshot, calendars) })
                root.addView(label("Доступны для изменений", 19))
                root.addView(label("Только отдельные события из последней сводки. Повторяющиеся серии меняются при подключении.", 14))
                snapshot.optJSONArray("events").objects().filter { event ->
                    event.optString("revision").isNotBlank() && calendars.any { it.optString("key") == event.optString("calendar") }
                }.sortedBy { it.optString("start") }.forEach { event ->
                    val time = offlineTime(event.optString("start"))
                    val button = action(time + "  ·  " + event.eventLabel()) { editor(snapshot, calendars, event) }
                    button.isEnabled = rows.none { row -> row.getJSONObject("op").let { op ->
                        (op.optString("uid") == event.optString("uid") || row.optString("acceptedUid") == event.optString("uid")) && op.optString("calendar") == event.optString("calendar")
                    } }
                    root.addView(button)
                }
            }
            last = key
        } catch (_: Exception) {
            if (last != "error") message("Не удалось прочитать очередь или данные календаря")
            last = "error"
        }
    }

    private fun confirm(prompt: String, apply: () -> Unit) {
        AlertDialog.Builder(this).setMessage(prompt).setNegativeButton("Отмена", null)
            .setPositiveButton("Подтвердить") { _, _ ->
                runCatching { apply(); render() }.onFailure { message("Не удалось сохранить изменение") }
            }.show()
    }

    private fun editor(snapshot: JSONObject, calendars: List<JSONObject>, event: JSONObject? = null, replace: String? = null) {
        val editing = event != null && replace == null
        val form = column()
        fun field(name: String, value: String): EditText {
            form.addView(label(name, 14))
            return EditText(this).apply { setSingleLine(); setText(value); form.addView(this) }
        }
        val title = field("Название", event?.optString("title").orEmpty())
        val calendar = Spinner(this).apply {
            adapter = ArrayAdapter(this@OfflineEventsActivity, android.R.layout.simple_spinner_dropdown_item,
                calendars.map { it.optString("name") })
            setSelection(calendars.indexOfFirst { it.optString("key") == event?.optString("calendar") }.coerceAtLeast(0))
            isEnabled = !editing
            form.addView(this)
        }
        val all = CheckBox(this).apply { text = "Весь день"; isChecked = event?.optBoolean("all_day") == true; form.addView(this) }
        val zone = ZoneId.systemDefault()
        val initial = LocalDateTime.now().withMinute(0).withSecond(0).withNano(0).plusHours(1)
        val fmt = DateTimeFormatter.ofPattern("uuuu-MM-dd HH:mm", java.util.Locale.ROOT).withResolverStyle(java.time.format.ResolverStyle.STRICT)
        fun display(key: String, default: LocalDateTime): String {
            val raw = event?.optString(key) ?: return default.format(fmt)
            if (all.isChecked) return raw.take(10)
            return offlineTime(raw, zone)
        }
        form.addView(label("Местное время · " + zone.id + ". Для целого дня укажите только даты. Конечная дата не включается.", 14))
        val start = field("Начало", display("start", initial))
        val end = field("Окончание", display("end", initial.plusHours(1)))
        all.setOnCheckedChangeListener { _, checked ->
            if (checked) {
                start.setText(start.text.take(10))
                end.setText(runCatching { LocalDate.parse(start.text).plusDays(1).toString() }.getOrDefault(""))
            } else {
                start.setText(start.text.take(10).toString() + " 09:00")
                end.setText(start.text.take(10).toString() + " 10:00")
            }
        }
        val location = field("Место", event?.optString("location").orEmpty())
        val members = if (editing) emptyList() else snapshot.optJSONArray("people").objects().map { p ->
            p.getString("id") to CheckBox(this).apply {
                text = p.optString("name")
                val ids = event?.optJSONArray("people")
                isChecked = ids != null && (0 until ids.length()).any { ids.optString(it) == p.optString("id") }
                form.addView(this)
            }
        }
        fun command(kind: String): JSONObject {
            val op = JSONObject().put("action", kind).put("calendar", calendars[calendar.selectedItemPosition].getString("key"))
                .put("offline_scope", snapshot.getString("offline_scope"))
            if (editing) op.put("uid", event!!.getString("uid")).put("revision", event.getString("revision"))
            return op
        }
        val dlg = AlertDialog.Builder(this).setTitle(if (editing) "Изменить событие" else "Новое событие")
            .setView(ScrollView(this).apply { addView(form) }).setNegativeButton("Отмена", null)
            .setPositiveButton("В очередь", null).apply { if (editing) setNeutralButton("Удалить", null) }.show()
        if (editing) dlg.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener {
            confirm("Удалить «" + event!!.optString("title") + "» при восстановлении связи?") {
                OfflineEvents.enqueue(this, scope, command("delete"), event.getString("title"))
                dlg.dismiss()
            }
        }
        dlg.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val name = title.text.toString().trim()
            if (name.isBlank()) { title.error = "Введите название"; return@setOnClickListener }
            try {
                val op = command(if (editing) "update" else "create").put("title", name)
                    .put("all_day", all.isChecked).put("location", location.text.toString().trim())
                if (all.isChecked) {
                    val a = LocalDate.parse(start.text)
                    val b = LocalDate.parse(end.text)
                    require(a < b)
                    op.put("start", a.toString()).put("end", b.toString())
                } else {
                    fun parse(field: EditText, key: String): OffsetDateTime {
                        if (editing && !event!!.optBoolean("all_day") && field.text.toString() == display(key, initial))
                            return OffsetDateTime.parse(event.getString(key))
                        val local = LocalDateTime.parse(field.text, fmt)
                        return OffsetDateTime.of(local, zone.rules.getValidOffsets(local).single())
                    }
                    val a = parse(start, "start")
                    val b = parse(end, "end")
                    require(a.isBefore(b))
                    op.put("start", a.format(DateTimeFormatter.ISO_OFFSET_DATE_TIME))
                        .put("end", b.format(DateTimeFormatter.ISO_OFFSET_DATE_TIME))
                }
                if (!editing) op.put("people", JSONArray(members.filter { it.second.isChecked }.map { it.first }))
                try {
                    OfflineEvents.enqueue(this, scope, op, name, replace)
                    dlg.dismiss()
                    render()
                } catch (_: Exception) { message("Не удалось сохранить. Проверьте очередь и подключение.") }
            } catch (_: Exception) { end.error = "Проверьте даты и время. Окончание должно быть позже начала." }
        }
    }
}
