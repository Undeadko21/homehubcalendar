package ru.homehub.calendar

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.TimeUnit

object Widgets {
    private const val PERIODIC = "widget-periodic"
    private const val NOW = "widget-now"
    const val ACTION_REFRESH = "ru.homehub.calendar.REFRESH"

    /** Фоновое обновление каждые 15 минут (минимум, который разрешает Android). */
    fun schedule(context: Context) {
        val req = PeriodicWorkRequestBuilder<RefreshWorker>(15, TimeUnit.MINUTES)
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .build()
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.UPDATE, req)
    }

    fun refreshNow(context: Context) {
        WorkManager.getInstance(context)
            .enqueueUniqueWork(NOW, ExistingWorkPolicy.REPLACE, OneTimeWorkRequestBuilder<RefreshWorker>().build())
    }

    /** Повторная проверка через некоторое время (например, подтверждение отправленных команд). */
    fun refreshLater(context: Context, seconds: Long) {
        WorkManager.getInstance(context).enqueueUniqueWork(
            "widget-later", ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<RefreshWorker>().setInitialDelay(seconds, TimeUnit.SECONDS)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build(),
        )
    }

    fun canPin(context: Context): Boolean =
        AppWidgetManager.getInstance(context).isRequestPinAppWidgetSupported

    /** Просит лаунчер поставить виджет на рабочий стол (Android 8+, если лаунчер умеет). */
    fun pin(context: Context): Boolean {
        val mgr = AppWidgetManager.getInstance(context)
        if (!mgr.isRequestPinAppWidgetSupported) return false
        return mgr.requestPinAppWidget(ComponentName(context, WidgetProvider::class.java), null, null)
    }

    fun ids(context: Context): IntArray =
        AppWidgetManager.getInstance(context).getAppWidgetIds(ComponentName(context, WidgetProvider::class.java))

    /** Перерисовать все виджеты из кэша. */
    fun renderAll(context: Context) {
        val mgr = AppWidgetManager.getInstance(context)
        val ids = ids(context)
        ids.forEach { mgr.updateAppWidget(it, build(context, it)) }
        mgr.notifyAppWidgetViewDataChanged(ids, R.id.w_list)
        mgr.notifyAppWidgetViewDataChanged(ids, R.id.w_list2)
    }

    private fun build(context: Context, id: Int): RemoteViews {
        val prefs = Prefs(context)
        val now = Date()
        val ru = Locale("ru")
        val cfg = WidgetPrefs(context).get(id)
        val sc = cfg.scale / 100f
        val opt = AppWidgetManager.getInstance(context).getAppWidgetOptions(id)
        val wDp = opt.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 250)
        val hDp = opt.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 110)
        // Широкий виджет — две колонки (сегодня | завтра), как у Apple.
        val mode = WidgetModes(context).get(id)
        val cols = mode == WidgetMode.AGENDA && cfg.days >= 2 && wDp >= 250 && hDp >= 90
        val rv = RemoteViews(context.packageName, if (cols) R.layout.widget_cols else R.layout.widget)
        // Шапка подстраивается под размер: в низком виджете остаётся одна строка с датой, в самом низком — только события.
        val showTop = when (cfg.header) { 1 -> true; 2 -> false; else -> hDp >= 70 }
        val twoLine = mode == WidgetMode.AGENDA && hDp >= 110
        rv.setViewVisibility(R.id.w_top, if (showTop) View.VISIBLE else View.GONE)
        rv.setViewVisibility(R.id.w_weekday, if (twoLine) View.VISIBLE else View.GONE)
        rv.setTextViewText(R.id.w_weekday, SimpleDateFormat("EEEE", ru).format(now).uppercase(ru))
        // Как у Apple: «ПОНЕДЕЛЬНИК» красным и крупное число; в низком виджете — одна красная строка.
        rv.setTextViewText(
            R.id.w_date,
            if (mode != WidgetMode.AGENDA) mode.title
            else if (twoLine) SimpleDateFormat("d", ru).format(now)
            else SimpleDateFormat("EEE, d MMMM", ru).format(now).uppercase(ru),
        )
        rv.setTextColor(R.id.w_date, context.getColor(if (twoLine) R.color.ink else R.color.red))
        rv.setTextViewTextSize(R.id.w_weekday, TypedValue.COMPLEX_UNIT_SP, 12f * sc)
        rv.setTextViewTextSize(R.id.w_date, TypedValue.COMPLEX_UNIT_SP, (if (twoLine) 34f else 14f) * sc)
        rv.setTextViewTextSize(R.id.w_status, TypedValue.COMPLEX_UNIT_SP, 11f * sc)
        rv.setTextViewTextSize(R.id.w_empty, TypedValue.COMPLEX_UNIT_SP, 14f * sc)
        if (cols) {
            rv.setTextViewText(R.id.w_title2, "ЗАВТРА")
            rv.setTextViewTextSize(R.id.w_title2, TypedValue.COMPLEX_UNIT_SP, 12f * sc)
            rv.setTextViewTextSize(R.id.w_empty2, TypedValue.COMPLEX_UNIT_SP, 13f * sc)
        }
        rv.setInt(R.id.w_bg, "setImageAlpha", (cfg.opacity * 255) / 100)
        val pad = if (hDp < 70 || wDp < 110) 6 else 12
        val padPx = (pad * context.resources.displayMetrics.density).toInt()
        rv.setViewPadding(R.id.w_content, padPx, padPx, padPx, padPx)

        val status = when {
            prefs.server == null -> "не подключено"
            prefs.lastOk == 0L -> prefs.lastError?.let { "нет связи" } ?: "загрузка…"
            prefs.lastError != null && now.time - prefs.lastOk > 45 * 60_000 ->
                "нет связи с " + SimpleDateFormat("HH:mm", ru).format(Date(prefs.lastOk))
            prefs.dataSource == "cloud" -> "облако " + SimpleDateFormat("HH:mm", ru).format(Date(prefs.lastOk))
            else -> SimpleDateFormat("HH:mm", ru).format(Date(prefs.lastOk))
        }
        rv.setTextViewText(R.id.w_status, status)
        rv.setViewVisibility(R.id.w_status, if (wDp >= 200) View.VISIBLE else View.GONE)

        // Список событий
        val svc = Intent(context, WidgetService::class.java).apply {
            putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
            putExtra("mode", mode.name)
            putExtra("width", wDp)
            data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME))
        }
        if (cols) svc.putExtra("col", 0).apply { data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME)) }
        rv.setRemoteAdapter(R.id.w_list, svc)
        rv.setEmptyView(R.id.w_list, R.id.w_empty)
        if (cols) {
            val svc2 = Intent(context, WidgetService::class.java).apply {
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                putExtra("col", 1)
                data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME))
            }
            rv.setRemoteAdapter(R.id.w_list2, svc2)
            rv.setEmptyView(R.id.w_list2, R.id.w_empty2)
            rv.setTextViewText(R.id.w_empty2, if (prefs.widgetJson == null) "" else "Свободно")
            rv.setPendingIntentTemplate(
                R.id.w_list2,
                PendingIntent.getActivity(
                    context, 1, Intent(context, MainActivity::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
                ),
            )
            rv.setOnClickPendingIntent(R.id.w_empty2, PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        rv.setTextViewText(
            R.id.w_empty,
            when {
                prefs.server == null -> "Откройте приложение, чтобы подключиться к календарю"
                mode != WidgetMode.AGENDA && prefs.widgetJson == null -> "Обновите календарь"
                mode == WidgetMode.NEXT -> "Нет ближайших событий"
                mode == WidgetMode.FAMILY -> "Сегодня свободно"
                mode == WidgetMode.WEEK -> "Обновите календарь"
                mode == WidgetMode.SHOPPING -> "Нет покупок"
                prefs.widgetJson == null -> prefs.lastError ?: "Загружаю…"
                else -> if (cols) "Свободно" else "Сегодня и завтра свободно"
            },
        )

        val open = PendingIntent.getActivity(
            context, 0, Intent(context, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        rv.setOnClickPendingIntent(R.id.w_head, open)
        rv.setOnClickPendingIntent(R.id.w_empty, open)
        rv.setPendingIntentTemplate(
            R.id.w_list,
            if (mode == WidgetMode.SHOPPING) PendingIntent.getBroadcast(
                context, id, Intent(context, WidgetShoppingReceiver::class.java)
                    .putExtra("widget", id).putExtra("scope", prefs.cacheScope),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
            ) else PendingIntent.getActivity(
                context, 1, Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
            ),
        )
        val refresh = PendingIntent.getBroadcast(
            context, 2, Intent(context, WidgetProvider::class.java).setAction(ACTION_REFRESH),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        rv.setOnClickPendingIntent(R.id.w_refresh, refresh)
        rv.setViewVisibility(R.id.w_refresh, if (prefs.server == null || wDp < 150) View.GONE else View.VISIBLE)
        return rv
    }
}

/** Обновляет данные (дом или облако), виджет и напоминания. */
class RefreshWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        withContext(Dispatchers.IO) { Sync.run(applicationContext) }
        return Result.success()
    }
}

/** Обновляем отсчёт на границе события, даже если сеть недоступна. */
class WidgetBoundaryWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        Widgets.renderAll(applicationContext)
        return Result.success()
    }

    companion object {
        fun schedule(context: Context, epochMs: Long) {
            val delay = (epochMs - System.currentTimeMillis()).coerceAtLeast(0L)
            val request = OneTimeWorkRequestBuilder<WidgetBoundaryWorker>()
                .setInitialDelay(delay, TimeUnit.MILLISECONDS).build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                "widget-boundary-$epochMs", ExistingWorkPolicy.KEEP, request,
            )
        }
    }
}
