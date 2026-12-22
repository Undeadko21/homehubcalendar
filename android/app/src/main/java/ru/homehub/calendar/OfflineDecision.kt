package ru.homehub.calendar

/** Некорректный ответ и потеря связи не дают права удалять команду. */
internal enum class OfflineDecision { DONE, ACCEPTED, RETRY, BLOCKED }

internal fun offlineDecision(code: Int, ok: Boolean, pending: Boolean?): OfflineDecision = when {
    code == 200 && ok && pending == false -> OfflineDecision.DONE
    code == 200 && ok && pending == true -> OfflineDecision.ACCEPTED
    code in listOf(400, 403, 404, 409, 422) -> OfflineDecision.BLOCKED
    else -> OfflineDecision.RETRY
}

internal fun offlineTime(raw: String, zone: java.time.ZoneId = java.time.ZoneId.systemDefault()): String {
    if (raw.length <= 10) return raw
    return runCatching {
        java.time.OffsetDateTime.parse(raw).atZoneSameInstant(zone)
            .format(java.time.format.DateTimeFormatter.ofPattern("uuuu-MM-dd HH:mm", java.util.Locale.ROOT))
    }.getOrElse { raw.take(16).replace('T', ' ') }
}

internal fun offlineFileKey(family: String): String {
    require(family.isNotBlank())
    return java.security.MessageDigest.getInstance("SHA-256").digest(family.encodeToByteArray())
        .joinToString("") { "%02x".format(it) }
}
