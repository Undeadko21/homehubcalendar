package ru.homehub.calendar

import android.app.Activity
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.widget.Button
import android.widget.LinearLayout
import android.widget.Toast
import java.util.UUID

/** Отложенное напоминание не должно повторно попадать в обычное расписание при очередной Sync. */
internal object Snooze {
    val minutes = listOf(5, 15, 30)
    private fun store(context: Context) = context.getSharedPreferences("snooze", Context.MODE_PRIVATE)

    fun action(context: Context, id: String, title: String, text: String, trip: String?,
               route: String?, take: String?, more: List<Notification.Action>): Notification.Action {
        val intent = Intent(context, SnoozeActivity::class.java)
            .setData(Uri.parse("homehub://delay/" + Uri.encode(id)))
            .putExtra("id", id).putExtra("title", title).putExtra("text", text)
            .putExtra("trip", trip).putExtra("route", route).putExtra("take", take)
            .putExtra("scope", Prefs(context).cacheScope)
            .putExtra("generation", store(context).getInt("generation", 0))
            .putParcelableArrayListExtra("more", ArrayList(more))
        val pi = PendingIntent.getActivity(context, 0, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return Notification.Action.Builder(Icon.createWithResource(context, R.drawable.ic_notify),
            if (more.isEmpty()) "Отложить" else "Отложить / ещё", pi).build()
    }

    private fun alarm(context: Context, id: String, extras: Bundle? = null): PendingIntent {
        val intent = Intent(context, SnoozeReceiver::class.java)
            .setData(Uri.parse("homehub://repeat/" + Uri.encode(id)))
        if (extras != null) intent.putExtras(extras)
        return PendingIntent.getBroadcast(context, 0, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun valid(context: Context, intent: Intent): Boolean {
        val prefs = Prefs(context)
        return prefs.notifyEnabled && prefs.cacheScope == intent.getStringExtra("scope") &&
            store(context).getInt("generation", 0) == intent.getIntExtra("generation", -1)
    }

    fun postpone(context: Context, intent: Intent, delay: Int): Boolean = synchronized(Reminders) {
        if (delay !in minutes || !valid(context, intent)) return false
        val id = intent.getStringExtra("id") ?: return false
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        if (manager.activeNotifications.none { it.id == id.hashCode() }) return false
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return false
        val token = UUID.randomUUID().toString()
        val extras = Bundle(intent.extras ?: return false).apply {
            remove("more")
            putString("token", token)
        }
        alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP,
            SystemClock.elapsedRealtime() + delay * 60_000L, alarm(context, id, extras))
        store(context).edit().putString("alarm:$id", token).apply()
        manager.cancel(id.hashCode())
        true
    }

    fun cancelAll(context: Context) {
        val prefs = store(context)
        val alarms = context.getSystemService(AlarmManager::class.java)
        prefs.all.keys.filter { it.startsWith("alarm:") }.forEach {
            alarms?.cancel(alarm(context, it.removePrefix("alarm:")))
        }
        prefs.edit().clear().putInt("generation", prefs.getInt("generation", 0) + 1).apply()
    }

    fun deliver(context: Context, intent: Intent) = synchronized(Reminders) {
        val id = intent.getStringExtra("id") ?: return@synchronized
        val token = intent.getStringExtra("token") ?: return@synchronized
        if (store(context).getString("alarm:$id", null) != token) return@synchronized
        store(context).edit().remove("alarm:$id").apply()
        if (!valid(context, intent) || !Reminders.notificationsAllowed(context)) return@synchronized
        Reminders.show(context, id, intent.getStringExtra("title").orEmpty(), intent.getStringExtra("text").orEmpty(),
            intent.getStringExtra("trip"), intent.getStringExtra("route"), intent.getStringExtra("take"))
    }
}

class SnoozeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = Snooze.deliver(context, intent)
}

class SnoozeActivity : Activity() {
    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!Snooze.valid(this, intent)) { finish(); return }
        title = "Напомнить ещё раз"
        setFinishOnTouchOutside(true)
        val options = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        fun choice(label: String, action: () -> Unit) {
            options.addView(Button(this).apply {
                text = label
                setOnClickListener {
                    action()
                    finish()
                }
            })
        }
        Snooze.minutes.forEach { delay ->
            choice("Через $delay мин") {
                val ok = runCatching { Snooze.postpone(this, intent, delay) }.getOrDefault(false)
                Toast.makeText(this, if (ok) "Отложено на $delay мин" else "Напоминание недоступно", Toast.LENGTH_SHORT).show()
            }
        }
        intent.getParcelableArrayListExtra<Notification.Action>("more")?.forEach { extra ->
            choice(extra.title.toString()) {
                if (Snooze.valid(this, intent)) runCatching { extra.actionIntent.send() }
            }
        }
        choice("Отмена") {}
        setContentView(options)
    }
}
