package ru.homehub.calendar

import android.content.Context
import android.system.Os
import android.webkit.CookieManager
import androidx.work.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant
import java.util.UUID

/** Запись только с сессией приложения. Облачный Outbox и токен виджета остаются отдельными. */
internal object OfflineEvents {
    private const val WORK = "offline-events"
    private fun file(c: Context, family: String) = File(c.noBackupFilesDir, "events-${offlineFileKey(family)}.json")

    private fun connected(c: Context, scope: String, family: String): Boolean {
        return Prefs(c).cacheScope == scope && family.isNotBlank() &&
            Outbox.snapshot(c)?.let { JSONObject(it).optString("offline_scope") } == family
    }

    @Synchronized
    fun entries(c: Context, family: String): List<JSONObject> {
        val f = file(c, family)
        val a = try { JSONArray(f.readText()) }
        catch (e: java.io.FileNotFoundException) {
            if (f.exists()) throw e
            return emptyList()
        }
        return List(a.length()) { a.getJSONObject(it) }
    }

    private fun save(c: Context, family: String, items: List<JSONObject>) {
        val f = file(c, family)
        val staged = File(f.parentFile, "${f.name}.new")
        try {
            staged.outputStream().use { out ->
                out.write(JSONArray(items).toString().encodeToByteArray())
                out.fd.sync()
            }
            Os.rename(staged.path, f.path)
        } finally { staged.delete() }
    }

    @Synchronized
    fun enqueue(c: Context, scope: String, op: JSONObject, title: String, replace: String? = null) {
        val family = op.getString("offline_scope")
        check(connected(c, scope, family))
        val items = entries(c, family).toMutableList()
        if (replace != null) check(items.removeAll { it.getJSONObject("op").getString("id") == replace && it.optBoolean("blocked") })
        val uid = op.optString("uid")
        check(uid.isEmpty() || items.none {
            val other = it.getJSONObject("op")
            (other.optString("uid") == uid || it.optString("acceptedUid") == uid) && other.optString("calendar") == op.optString("calendar")
        })
        op.put("id", UUID.randomUUID().toString())
        items.add(JSONObject().put("op", op).put("title", title).put("status", "В очереди"))
        save(c, family, items)
        runCatching { schedule(c, true) }  // Уже записано. Следующий Sync снова подхватит очередь.
    }

    @Synchronized
    fun discard(c: Context, scope: String, family: String, id: String) {
        check(connected(c, scope, family))
        val items = entries(c, family)
        save(c, family, items.filterNot { it.getJSONObject("op").getString("id") == id && it.optBoolean("blocked") })
    }

    fun schedule(c: Context, append: Boolean = false) {
        val scope = Prefs(c).cacheScope
        val request = OneTimeWorkRequestBuilder<OfflineEventWorker>()
            .setInputData(workDataOf("scope" to scope))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
        WorkManager.getInstance(c).enqueueUniqueWork("$WORK-$scope",
            if (append) ExistingWorkPolicy.APPEND_OR_REPLACE else ExistingWorkPolicy.KEEP, request)
    }

    private fun post(base: String, path: String, payload: JSONObject): Pair<Int, JSONObject> {
        val url = URL(base.trimEnd('/') + path)
        val conn = url.openConnection() as HttpURLConnection
        try {
            conn.instanceFollowRedirects = false
            conn.connectTimeout = 6000
            conn.readTimeout = 10000
            conn.requestMethod = "POST"
            conn.doOutput = true
            conn.setRequestProperty("Content-Type","application/json")
            conn.setRequestProperty("User-Agent","HomeHubApp/" + BuildConfig.VERSION_NAME + " (Android)")
            CookieManager.getInstance().getCookie(url.toString())?.let { conn.setRequestProperty("Cookie", it) }
            val bytes = payload.toString().encodeToByteArray()
            conn.setFixedLengthStreamingMode(bytes.size)
            conn.outputStream.use { it.write(bytes) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val raw = stream?.bufferedReader()?.use { it.readText() }
            return code to (runCatching { JSONObject(raw ?: "") }.getOrNull() ?: JSONObject())
        } finally { conn.disconnect() }
    }

    suspend fun sync(c: Context, scope: String): Boolean {
        val prefs = Prefs(c)
        if (scope != prefs.cacheScope) return true
        val base = prefs.primary ?: return true
        val snap = Outbox.snapshot(c)?.let(::JSONObject) ?: return true
        val family = snap.optString("offline_scope")
        if (family.isBlank()) return true
        var refresh = false
        var retry = false
        var accepted = false
        for (row in entries(c, family)) {
            if (row.optBoolean("blocked")) continue
            currentCoroutineContext().ensureActive()
            if (!connected(c, scope, family)) return true
            val op = row.getJSONObject("op")
            val id = op.getString("id")
            val (code, result) = when {
                op.optString("offline_scope") != family -> 409 to JSONObject()
                else -> try { post(base, "/api/offline/event", op) }
                        catch (_: java.io.IOException) { 0 to JSONObject() }
            }
            currentCoroutineContext().ensureActive()
            if (!connected(c, scope, family)) return true
            val decision = offlineDecision(code, result.opt("ok") == true, result.opt("pending") as? Boolean)
            val blocked = decision == OfflineDecision.BLOCKED
            synchronized(this) {
                val items = entries(c, family).toMutableList()
                val current = items.find { it.getJSONObject("op").getString("id") == id } ?: return@synchronized
                if (decision == OfflineDecision.ACCEPTED) {
                    current.put("status", "Принято сервером · ожидается запись в календарь")
                        .put("acceptedUid", result.optString("uid"))
                    accepted = true
                } else if (decision == OfflineDecision.DONE) {
                    items.remove(current)
                    refresh = true
                } else {
                    val message = when (code) {
                        401 -> "Войдите в календарь и повторите"
                        409 -> result.optJSONObject("detail")?.optString("message")?.takeIf { it.isNotBlank() }
                            ?: "Конфликт. Проверьте подключение и актуальную версию"
                        400, 403, 404, 422 -> "Изменение не принято. Проверьте доступ и данные"
                        else -> "Ожидает повторной отправки"
                    }
                    current.put("status", message).put("blocked", blocked)
                    if (code == 409) refresh = true
                    if (!blocked && code != 401) retry = true
                }
                save(c, family, items)
            }
            if (retry || code == 401) break
        }
        currentCoroutineContext().ensureActive()
        if (!connected(c, scope, family)) return true
        if (refresh) Widgets.refreshNow(c)
        if (accepted) Widgets.refreshLater(c, 60)
        val items = entries(c, family)
        val conflicts = items.count { it.optBoolean("blocked") }
        val stats = JSONObject().put("pending", items.size - conflicts).put("conflicts", conflicts)
        if (prefs.lastOk > 0) stats.put("synced_at", Instant.ofEpochMilli(prefs.lastOk).toString())
        runCatching { post(base, "/api/devices/sync", stats) }
        return !retry
    }
}

class OfflineEventWorker(c: Context, params: WorkerParameters) : CoroutineWorker(c, params) {
    override suspend fun doWork() = withContext(Dispatchers.IO) {
        try {
            val scope = inputData.getString("scope") ?: return@withContext Result.failure()
            if (OfflineEvents.sync(applicationContext, scope)) Result.success() else Result.retry()
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { Result.retry() }
    }
}
