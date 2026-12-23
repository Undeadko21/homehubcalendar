package ru.homehub.calendar

import android.content.res.AssetManager
import android.net.Uri
import android.webkit.WebResourceResponse

/**
 * Код из подписанного APK под origin настроенного сервера. Сессия, API,
 * загрузка вложений и SSE остаются обычными запросами WebView.
 */
internal class CalendarShell(private val assets: AssetManager, base: String) {
    private val origin = Uri.parse(base)
    private val fileName = Regex("(assets/)?[a-zA-Z0-9_-]+[.](js|css|svg|png|webmanifest)")
    fun sameOrigin(url: Uri) = url.scheme == origin.scheme && url.authority == origin.authority

    fun index(): String = assets.open("calendar/index.html").bufferedReader().useLines { lines ->
        lines.filterNot { "fonts.googleapis.com" in it || "fonts.gstatic.com" in it }
            .joinToString("\n").replace("<head>", """<head>
                <meta http-equiv="Content-Security-Policy" content="frame-src 'none'; object-src 'none'; script-src 'self'; base-uri 'self'">""")
    }

    fun resource(url: Uri): WebResourceResponse? {
        val path = url.encodedPath ?: return null
        if (!sameOrigin(url) || !path.startsWith("/__hh_android/")) return null
        val name = path.removePrefix("/__hh_android/")
        if (!fileName.matches(name)) return missing()
        val mime = when (name.substringAfterLast('.')) {
            "js" -> "application/javascript"
            "css" -> "text/css"
            "png" -> "image/png"
            "svg" -> "image/svg+xml"
            else -> "application/manifest+json"
        }
        val stream = try { assets.open("calendar/$name") } catch (_: java.io.IOException) { return missing() }
        return WebResourceResponse(mime, if (mime == "image/png") null else "UTF-8", 200, "OK", emptyMap(), stream)
    }

    private fun missing() = WebResourceResponse("text/plain", "UTF-8", 404, "Not Found", emptyMap(), null)
}
