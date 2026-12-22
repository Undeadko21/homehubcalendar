package ru.homehub.calendar

import android.content.Context
import org.json.JSONObject

/**
 * Единый путь обновления данных: выбранный сервер (приоритет VPS), затем
 * облачный снимок. Из снимка обновляются виджет и напоминания.
 */
object Sync {
    fun run(context: Context): Boolean {
        val prefs = Prefs(context)
        // При обновлении подхватываем также команды, сохранённые до перезапуска приложения.
        Outbox.schedule(context)

        var json: String? = null
        var source = "home"
        var error: String? = null

        val scope = prefs.cacheScope
        val public = prefs.publicUrl?.takeIf { it == Prefs.VPS }
        prefs.primary?.let { base ->
            val token = if (base == public) prefs.widgetToken else null
            try {
                json = Api.get(base, "/api/snapshot", 6000, token)
                source = if (base == public) "public" else "home"
            } catch (e: ApiException) {
                error = e.message
                if (e.message?.contains("404") == true) runCatching {
                    val widget = Api.get(base, "/api/widget?days=2")
                    if (prefs.cacheScope != scope) return false
                    prefs.saveWidget(scope, widget)
                    prefs.lastOk = System.currentTimeMillis(); prefs.lastError = null; prefs.dataSource = "home"
                    Widgets.renderAll(context)
                    return true
                }
            } catch (e: Exception) {
                error = "Нет связи с календарём"
            }
        }
        if (json == null) {
            val url = prefs.cloudUrl
            val key = prefs.cloudKey
            if (url != null && key != null) {
                try {
                    json = Cloud.fetch(url, key)
                    source = "cloud"
                } catch (e: Exception) {
                    error = (error ?: "Нет связи с календарём") + "; облако: " + (e.message ?: "недоступно")
                }
            }
        }
        if (scope != prefs.cacheScope) return false
        val text = json
        if (text == null) {
            prefs.lastError = error ?: "Нет связи с календарём"
            Widgets.renderAll(context)
            return false
        }
        return try {
            val root = JSONObject(text)
            Outbox.saveSnapshot(context, text, scope)
            synchronized(Outbox) {
                if (prefs.cacheScope != scope) return false
                root.optJSONArray("applied")?.let { a ->
                    val changed = Outbox.dropApplied(context, (0 until a.length()).map { a.getString(it) }.toSet())
                    if (changed) Outbox.schedule(context, afterCurrent = true)
                }
            }
            prefs.saveWidget(scope, root.getJSONObject("widget").toString())
            prefs.lastOk = System.currentTimeMillis()
            prefs.lastError = null
            prefs.dataSource = source
            synchronized(Reminders) {
                if (prefs.cacheScope != scope) return false
                LiveUpdates.reconcile(context, root)
                if (prefs.notifyEnabled) Reminders.apply(context, root.getJSONArray("reminders"))
            }
            Widgets.renderAll(context)
            OfflineEvents.schedule(context)
            true
        } catch (e: Exception) {
            prefs.lastError = "Не удалось разобрать данные"
            Widgets.renderAll(context)
            false
        }
    }
}
