package com.ghettodevelopers.leotena

import android.net.Uri

/**
 * Logcat can be read by other apps on rooted or debug-enabled devices.
 * Never write signed stream paths, query tokens or keys there; the host is enough to debug.
 */
internal fun safeUrlForLogs(rawUrl: String?): String {
    if (rawUrl.isNullOrBlank()) return "<url>"
    val uri = runCatching { Uri.parse(rawUrl) }.getOrNull() ?: return "<url>"
    val scheme = uri.scheme ?: return "<url>"
    val host = uri.host ?: return "<url>"
    return "$scheme://$host"
}
