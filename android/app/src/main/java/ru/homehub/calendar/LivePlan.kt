package ru.homehub.calendar

import android.app.*
import android.content.*
import android.net.Uri
import android.os.Build
import android.widget.Toast
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.util.UUID

internal data class LiveEvent(
    val id: String, val title: String, val end: Long,
    val begin: Long = 0, val people: Set<String> = emptySet(),
    val departure: Boolean = false, val warning: String = "", val trip: Boolean = false,
) {
    // Один экземпляр повтора. Перенос не даёт разрешения на новый запуск.
    val key = UUID.nameUUIDFromBytes("$id/$begin/$departure".toByteArray()).toString()
    val signature get() = "$key/$end/$warning"
}

internal object LivePlan {
    private fun millis(s: String) = runCatching { Instant.parse(s).toEpochMilli() }.getOrNull()

    fun events(root: JSONObject, now: Long, excluded: Set<String>, people: Set<String>): List<LiveEvent> {
        val raw = visibleEvents(root.optJSONArray("events") ?: JSONArray(), JSONArray(excluded).toString())
        val result = raw.objects().mapNotNull { e ->
            val start = millis(e.optString("start")) ?: return@mapNotNull null
            val end = millis(e.optString("end")) ?: return@mapNotNull null
            if (end <= now || start >= end || e.optBoolean("all_day") || e.optBoolean("cancelled") ||
                e.optJSONObject("absent") != null || !e.optBoolean("tentative_remind", true) ||
                e.optString("id").isBlank()) return@mapNotNull null
            val ids = e.optJSONArray("people") ?: JSONArray()
            LiveEvent(e.getString("id"), e.eventLabel(), end, start,
                (0 until ids.length()).map { ids.getString(it) }.toSet(), trip = e.optJSONObject("duty") != null)
        }.sortedBy { it.begin }
        // По одному ближайшему событию на участника, включая встречи с одинаковым началом.
        val nextByPerson = mutableMapOf<String, LiveEvent>()
        val simultaneous = result.groupBy { it.begin }.filterValues { it.size > 1 }
        val meetings = result.asReversed().map { event ->
            val participants = event.people.ifEmpty { setOf("") }
            val overlap = simultaneous[event.begin]?.firstOrNull {
                it.id != event.id && it.people.ifEmpty { setOf("") }.any(participants::contains)
            }
            val next = overlap ?: participants.mapNotNull { nextByPerson[it] }.minByOrNull { it.begin }
                ?.takeIf { it.begin < event.end + 600000 }
            participants.forEach { nextByPerson[it] = event }
            val gap = next?.let { it.begin - event.end }
            event.copy(warning = when {
                gap == null -> ""
                gap < 0 -> "Встречи пересекаются"
                gap < 60000 -> "Дальше без перерыва"
                else -> "Перерыв всего ${gap / 60000} мин"
            })
        }.asReversed()
        // Поездки могут быть скрыты как отдельные строки. Проверяем доступность родительского события.
        val byId = meetings.associateBy { it.id }
        val trips = root.optJSONArray("reminders").objects().mapNotNull { r ->
            val id = r.optString("id")
            val start = r.optString("start")
            if (!id.startsWith("go:") || start.isBlank() || !id.endsWith(":$start")) return@mapNotNull null
            val duty = id.removePrefix("go:").removeSuffix(":$start")
            val parent = byId[duty.substringBeforeLast(':')] ?: return@mapNotNull null
            val at = millis(r.optString("at")) ?: return@mapNotNull null
            val who = r.optJSONArray("people") ?: JSONArray()
            if (at <= now || people.isNotEmpty() && (0 until who.length()).none { who.optString(it) in people })
                return@mapNotNull null
            LiveEvent(duty, parent.title, at, at, departure = true, trip = true)
        }
        return meetings + trips
    }

    fun list(c: Context, root: JSONObject, now: Long = System.currentTimeMillis()): List<LiveEvent> {
        val prefs = Prefs(c)
        val hidden = JSONArray(prefs.hidden ?: "[]")
        val excluded = LiveUpdates.prefs(c).getStringSet("excluded", emptySet()).orEmpty() +
            (0 until hidden.length()).map { hidden.getString(it) }
        return events(root, now, excluded, prefs.notifyPeople.split(",").filter { it.isNotBlank() }.toSet())
    }

    fun lookup(c: Context, key: String): LiveEvent? = runCatching {
        val root = JSONObject(Outbox.snapshot(c) ?: return null)
        list(c, root).firstOrNull { it.key == key }
    }.getOrNull()

    fun reminderEvent(c: Context, id: String): LiveEvent? {
        if (Prefs(c).sessionLocked) return null
        if (!id.startsWith("event:") && !id.startsWith("duty:")) return null
        val root = runCatching { JSONObject(Outbox.snapshot(c) ?: return null) }.getOrNull() ?: return null
        return list(c, root).firstOrNull { e ->
            if (e.departure) id.startsWith("duty:${e.id}:")
            else !e.trip && id.startsWith("event:${e.id}:") &&
                millis(id.removePrefix("event:${e.id}:").substringBeforeLast(':')) == e.begin
        }
    }

    fun timerAction(c: Context, event: LiveEvent): Notification.Action {
        val title = when {
            event.departure -> "До выезда"
            event.begin > System.currentTimeMillis() -> "К началу"
            else -> "Таймер"
        }
        return Notification.Action.Builder(null, title, action(c, event.key, "select")).build()
    }

    private fun action(c: Context, key: String, kind: String): PendingIntent {
        val scope = Prefs(c).cacheScope
        val intent = Intent(c, LiveReceiver::class.java).setData(Uri.parse("homehub://$kind/$scope/$key"))
        return PendingIntent.getBroadcast(c, 0, intent, PendingIntent.FLAG_IMMUTABLE)
    }

    fun selected(c: Context) = LiveUpdates.prefs(c).getStringSet("planned", emptySet()).orEmpty().toSet()

    private fun remember(c: Context, keys: Set<String>) {
        LiveUpdates.prefs(c).edit().putStringSet("planned", keys).apply()
    }

    fun exact(c: Context) = Build.VERSION.SDK_INT < 31 ||
        c.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()

    private fun arm(c: Context, e: LiveEvent) {
        val alarm = c.getSystemService(AlarmManager::class.java)
        val pi = action(c, e.key, "begin")
        if (exact(c)) try {
            alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, e.begin, pi)
            return
        } catch (_: SecurityException) { /* разрешение отозвали */ }
        alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, e.begin, pi)
    }

    fun remove(c: Context, key: String) = synchronized(Reminders) {
        c.getSystemService(AlarmManager::class.java).cancel(action(c, key, "begin"))
        remember(c, selected(c) - key)
    }

    fun select(c: Context, key: String) = synchronized(Reminders) {
        val e = lookup(c, key)
        val message = when {
            e == null || Prefs(c).sessionLocked -> "Проверьте событие в календаре"
            !Reminders.notificationsAllowed(c) -> "Включите уведомления"
            !e.departure && e.begin > System.currentTimeMillis() -> {
                arm(c, e)
                remember(c, selected(c) + key)
                if (exact(c)) "Таймер включится в начале встречи" else "Таймер запланирован. Возможна задержка Android"
            }
            LiveUpdates.start(c, e) -> "Таймер запущен"
            else -> "Проверьте канал таймера"
        }
        Toast.makeText(c, message, Toast.LENGTH_SHORT).show()
    }

    fun clear(c: Context) = synchronized(Reminders) {
        selected(c).forEach { remove(c, it) }
        LiveUpdates.stop(c)
    }

    fun restore(c: Context): Unit = synchronized(Reminders) {
        if (selected(c).isEmpty()) return
        val root = Outbox.snapshot(c) ?: return
        LiveUpdates.reconcile(c, JSONObject(root))
    }

    fun reconcile(c: Context, events: List<LiveEvent>) {
        val now = System.currentTimeMillis()
        val due = mutableListOf<LiveEvent>()
        for (key in selected(c)) {
            val e = events.find { it.key == key }
            if (e == null || e.begin <= now) {
                remove(c, key)
                if (e != null) due.add(e)
            } else arm(c, e)
        }
        due.maxWithOrNull(compareBy<LiveEvent> { it.begin }.thenBy { it.key })?.let {
            if (!Prefs(c).sessionLocked) LiveUpdates.start(c, it)
        }
    }
}

class LiveReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = synchronized(Reminders) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED) {
            LivePlan.restore(context)
            return
        }
        val uri = intent.data ?: return
        val key = uri.lastPathSegment ?: return
        if (uri.pathSegments.firstOrNull() != Prefs(context).cacheScope) return
        if (uri.host == "select") LivePlan.select(context, key)
        else if (uri.host == "begin" && key in LivePlan.selected(context)) {
            LivePlan.restore(context)
        }
    }
}
