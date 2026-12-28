package ru.homehub.calendar

import android.app.*
import android.content.*
import android.net.Uri
import android.os.Bundle
import android.webkit.CookieManager
import android.widget.*
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.net.URL
import java.time.Instant
import javax.net.ssl.HttpsURLConnection

// Ссылки не попадают в снимок, PendingIntent и текст уведомления.
class JoinActivity : Activity() {
    companion object {
        internal fun action(c: Context, event: LiveEvent): Notification.Action {
            val i = Intent(c, JoinActivity::class.java)
                .setData(Uri.parse("homehub://join/" + Prefs(c).cacheScope + "/" + event.key))
            val pi = PendingIntent.getActivity(c, 0, i, PendingIntent.FLAG_IMMUTABLE)
            return Notification.Action.Builder(null, "Подключиться", pi).build()
        }

        internal fun meeting(row: JSONObject): Pair<String, String>? {
            for (field in listOf("url", "location", "description")) {
                for (match in Regex("""https://[^\s<>"']+""", RegexOption.IGNORE_CASE)
                    .findAll(row.optString(field))) {
                    val link = match.value.trimEnd('.', ',', ')', ']', ';').replace("&amp;", "&")
                    val uri = runCatching { URI(link) }.getOrNull() ?: continue
                    val host = uri.host?.lowercase() ?: continue
                    if (uri.rawUserInfo != null || uri.port !in setOf(-1, 443) || uri.rawPath.length < 2) continue
                    val name = when {
                        host in setOf("teams.microsoft.com", "teams.cloud.microsoft", "teams.live.com") -> "Teams"
                        host == "meet.google.com" -> "Google Meet"
                        host == "zoom.us" || host.endsWith(".zoom.us") || host == "zoom.com" || host.endsWith(".zoom.com") -> "Zoom"
                        else -> continue
                    }
                    return name to link
                }
            }
            return null
        }
    }

    private fun find(event: LiveEvent): Pair<String, String>? {
        val path = "/api/events?start=" + Uri.encode(Instant.ofEpochMilli(event.begin).toString()) +
            "&end=" + Uri.encode(Instant.ofEpochMilli(event.end).toString())
        val con = URL(Prefs.VPS + path).openConnection() as HttpsURLConnection
        con.instanceFollowRedirects = false
        con.useCaches = false
        con.connectTimeout = 6000
        con.readTimeout = 6000
        CookieManager.getInstance().getCookie(Prefs.VPS)?.let { con.setRequestProperty("Cookie", it) }
        return try {
            if (con.responseCode != 200) throw java.io.IOException()
            val rows = JSONArray(con.inputStream.bufferedReader().use { it.readText() })
            val row = rows.objects().firstOrNull {
                it.optString("id") == event.id &&
                    Instant.parse(it.getString("start")).toEpochMilli() == event.begin
            } ?: return null
            meeting(row)
        } finally { con.disconnect() }
    }

    private fun selected(): LiveEvent? {
        val uri = intent.data ?: return null
        val prefs = Prefs(this)
        if (prefs.primary != Prefs.VPS || prefs.sessionLocked ||
            uri.pathSegments.firstOrNull() != prefs.cacheScope) return null
        return LivePlan.lookup(this, uri.lastPathSegment ?: return null)
            ?.takeIf { !it.trip && it.begin <= System.currentTimeMillis() }
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val message = TextView(this).apply { text = "Ищу ссылку на встречу…"; textSize = 18f }
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(48, 96, 48, 48)
            addView(message)
        }
        setContentView(box)
        val event = selected()
        if (event == null) {
            message.text = "Откройте календарь и проверьте подключение к HomeHub и время встречи."
            return
        }
        Thread {
            val found = runCatching { find(event) }
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                if (selected()?.key != event.key) return@runOnUiThread finish()
                val target = found.getOrNull()
                message.text = when {
                    found.isFailure -> "Нет доступа. Проверьте интернет и вход в календарь."
                    target == null -> "В событии нет ссылки Teams, Zoom или Google Meet."
                    else -> target.first
                }
                if (target != null) box.addView(Button(this).apply {
                    text = "Открыть " + target.first
                    setOnClickListener {
                        if (selected()?.key != event.key) return@setOnClickListener finish()
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(target.second)))
                            finish()
                        } catch (_: ActivityNotFoundException) {
                            message.text = "Нет приложения для открытия ссылки."
                        }
                    }
                })
                box.addView(Button(this).apply { text = "К календарю"; setOnClickListener {
                    startActivity(Intent(this@JoinActivity, MainActivity::class.java))
                    finish()
                } })
            }
        }.start()
    }
}
