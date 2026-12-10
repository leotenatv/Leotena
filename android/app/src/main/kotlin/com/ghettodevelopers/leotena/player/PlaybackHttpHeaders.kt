package com.ghettodevelopers.leotena.player

import android.net.Uri

/** Mirrors Dart [playback_http_headers.dart]. */
object PlaybackHttpHeaders {

    private val BROWSER_ONLY_HEADERS = setOf(
        "sec-fetch-dest",
        "sec-fetch-mode",
        "sec-fetch-site",
        "sec-fetch-user",
        "upgrade-insecure-requests",
        "sec-ch-ua",
        "sec-ch-ua-mobile",
        "sec-ch-ua-platform",
    )

    private val HOP_BY_HOP_HEADERS = setOf(
        "connection",
        "keep-alive",
        "proxy-connection",
        "transfer-encoding",
        "upgrade",
        "host",
        "content-length",
    )

    private val BARE_IP = Regex("""^\d{1,3}(?:\.\d{1,3}){3}$""")
    private val MANIFEST_PHP = Regex("""/manifest\.php(\?|#|$)""", RegexOption.IGNORE_CASE)
    private val STREAM_PHP = Regex("""/stream\.php(\?|#|$)""", RegexOption.IGNORE_CASE)

    const val EXO_USER_AGENT = "ExoPlayer/2.19.1 (Linux;Android 13)"
    const val VLC_USER_AGENT = "VLC/3.0.20 LibVLC/3.0.20"

    private fun isBareIp(host: String): Boolean = BARE_IP.matches(host)

    private fun isManifestPhp(url: String): Boolean = MANIFEST_PHP.containsMatchIn(url.trim())

    private fun isStreamPhp(url: String): Boolean = STREAM_PHP.containsMatchIn(url.trim())

    private fun isMediaPhp(url: String): Boolean = isManifestPhp(url) || isStreamPhp(url)

    /**
     * Direct playlists, files and IPTV panel links. Page headers (Origin, Referer of the
     * stream host, Sec-Fetch-Dest: document) make these HTTP(S) servers return 403.
     * `.php` gateways and `tok_<jwt>` CDNs are not direct media.
     */
    fun isDirectMediaUrl(rawUrl: String): Boolean {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return false
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return false
        val scheme = uri.scheme?.lowercase().orEmpty()
        if (scheme != "http" && scheme != "https") return false
        val path = uri.path?.lowercase().orEmpty()
        // .php gateways (incl. manifest.php) keep page-style headers.
        if (path.contains(".php")) return false
        if (CdnTokenHeaders.isTokenizedCdnUrl(trimmed)) return false
        // Path extension, ?format=m3u8 style hints, tokenised paths (index.m3u8;jsessionid,
        // /index.m3u8/), upper-case / percent-encoded names and raw IPTV panel links
        // (http://ip:port/live/user/pass/1) are all direct media — never page headers.
        if (StreamUrlClassifier.hasMediaSignature(trimmed)) return true
        // Extension-less plain-HTTP links (Xtream / raw TS) that are not gateway pages.
        // HTTPS pages keep browser headers.
        return scheme == "http" && !StreamUrlClassifier.isGatewayUrl(trimmed)
    }

    fun defaultsForUrl(rawUrl: String): Map<String, String> {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return emptyMap()
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return emptyMap()
        if (uri.scheme.isNullOrBlank() || uri.host.isNullOrBlank()) return emptyMap()
        if (!uri.scheme.equals("http", ignoreCase = true) &&
            !uri.scheme.equals("https", ignoreCase = true)
        ) return emptyMap()

        val port = when (uri.port) {
            -1, 80, 443 -> ""
            else -> ":${uri.port}"
        }
        val cdnOrigin = "${uri.scheme}://${uri.host}$port"

        if (isDirectMediaUrl(trimmed)) {
            val headers = linkedMapOf(
                "User-Agent" to PlayerRuntimeConfig.pageUserAgent,
                "Accept" to "*/*",
                "Accept-Language" to "en-US,en;q=0.9,sw;q=0.8",
                "Connection" to "keep-alive",
            )
            // Bare-IP IPTV panels often 403 without a matching Referer.
            val host = uri.host.orEmpty()
            if (isBareIp(host)) {
                headers["Referer"] = "$cdnOrigin/"
                headers["Origin"] = cdnOrigin
            }
            return headers
        }

        // Tokenized CDN media (`tok_<jwt>`) and `manifest.php` / `stream.php` endpoints are media
        // requests, not HTML page navigations. Never attach Sec-Fetch-* or X-Requested-With.
        if (CdnTokenHeaders.isTokenizedCdnUrl(trimmed) || isMediaPhp(trimmed)) {
            val tokenPair = CdnTokenHeaders.refererOriginForUrl(trimmed)
            val referer = tokenPair?.first ?: "$cdnOrigin/"
            val origin = tokenPair?.second ?: cdnOrigin
            return linkedMapOf(
                "Referer" to referer,
                "Origin" to origin,
                "User-Agent" to PlayerRuntimeConfig.pageUserAgent,
                "Accept" to if (isMediaPhp(trimmed)) {
                    "application/dash+xml,application/vnd.apple.mpegurl,*/*;q=0.8"
                } else {
                    "*/*"
                },
                "Accept-Language" to "en-US,en;q=0.9,sw;q=0.8",
                "Connection" to "keep-alive",
            )
        }

        val tokenPair = CdnTokenHeaders.refererOriginForUrl(trimmed)
        val referer = tokenPair?.first ?: "$cdnOrigin/"
        val origin = tokenPair?.second ?: cdnOrigin

        val headers = linkedMapOf(
            "Referer" to referer,
            "Origin" to origin,
            "User-Agent" to PlayerRuntimeConfig.pageUserAgent,
            "Connection" to "keep-alive",
            "Accept-Language" to "en-US,en;q=0.9,sw;q=0.8",
            "Accept" to
                "text/html,application/xhtml+xml,application/xml;q=0.9," +
                "image/avif,image/webp,image/apng,*/*;q=0.8",
        )
        if (isEmbedLike(trimmed)) {
            headers["X-Requested-With"] = PlayerRuntimeConfig.packageMarker()
        }
        return headers
    }

    private fun isEmbedLike(url: String): Boolean =
        !isDirectMediaUrl(url) &&
            !isMediaPhp(url) &&
            !CdnTokenHeaders.isTokenizedCdnUrl(url) &&
            (url.contains(".php", ignoreCase = true) ||
                url.contains("/watch/", ignoreCase = true) ||
                StreamUrlClassifier.shouldUseWebViewForUrl(url))

    /**
     * Defaults for [streamUrl] overlaid with [sessionHeaders] (API wins).
     * - Header names are de-duplicated case-insensitively (`referer` vs `Referer`), last one wins.
     * - Blank values are dropped.
     * - `X-Requested-With` defaults to this app's package id on embed/gateway hosts and is
     *   removed from direct/tokenized/manifest media requests (CDNs 403 it).
     */
    fun merge(sessionHeaders: Map<String, String>, streamUrl: String): LinkedHashMap<String, String> {
        val byLower = LinkedHashMap<String, Pair<String, String>>()
        fun put(rawName: String, rawValue: String) {
            val key = canonicalName(rawName.trim())
            val value = rawValue.trim()
            if (key.isEmpty() || value.isEmpty()) return
            byLower[key.lowercase()] = key to value
        }
        defaultsForUrl(streamUrl).forEach { (k, v) -> put(k, v) }
        sessionHeaders.forEach { (k, v) -> put(k, v) }
        if (!byLower.containsKey("user-agent")) put("User-Agent", OrizonStreamClient.USER_AGENT)
        if (!byLower.containsKey("accept")) put("Accept", "*/*")
        if (!byLower.containsKey("connection")) put("Connection", "keep-alive")

        val direct = isDirectMediaUrl(streamUrl)
        val tokenizedOrManifest =
            CdnTokenHeaders.isTokenizedCdnUrl(streamUrl) || isMediaPhp(streamUrl)

        if (direct || tokenizedOrManifest) {
            byLower.remove("x-requested-with")
            BROWSER_ONLY_HEADERS.forEach { byLower.remove(it) }
        }

        val merged = LinkedHashMap<String, String>()
        byLower.values.forEach { (k, v) -> merged[k] = v }
        if (direct) {
            val host = runCatching { Uri.parse(streamUrl.trim()).host }.getOrNull()
                ?.lowercase()
                .orEmpty()
            // Keep Referer/Origin for bare-IP IPTV (they 403 without it). Strip for named CDNs.
            if (host.isNotEmpty() && !isBareIp(host)) {
                val originKey = merged.keys.firstOrNull { it.equals("Origin", ignoreCase = true) }
                val refererKey = merged.keys.firstOrNull { it.equals("Referer", ignoreCase = true) }
                if (originKey != null && merged[originKey].orEmpty().lowercase().contains(host)) {
                    merged.remove(originKey)
                }
                if (refererKey != null && merged[refererKey].orEmpty().lowercase().contains(host)) {
                    merged.remove(refererKey)
                }
            }
            merged["Accept"] = "*/*"
        }
        return merged
    }

    /** Removes hop-by-hop headers before handing headers to OkHttp (avoids HTTP/2 PROTOCOL_ERROR). */
    fun sanitizeForTransport(headers: Map<String, String>): LinkedHashMap<String, String> {
        val out = LinkedHashMap<String, String>()
        headers.forEach { (k, v) ->
            val key = k.trim()
            val value = v.trim()
            if (key.isEmpty() || value.isEmpty()) return@forEach
            if (key.lowercase() in HOP_BY_HOP_HEADERS) return@forEach
            out[key] = value
        }
        return out
    }

    /**
     * Clean navigation headers for `WebView.loadUrl(url, headers)`.
     * Strips hop-by-hop (`Connection`), browser-managed (`Sec-Fetch-*`, `Upgrade-Insecure-Requests`),
     * `Origin` (invalid on GET document navigations), `Accept` (let Chromium send its genuine
     * document Accept header), and `User-Agent` (configured on WebSettings).
     * Guarantees `X-Requested-With` is present for app-gated embed/watch pages.
     */
    fun sanitizeForWebView(
        headers: Map<String, String>,
        rawUrl: String = "",
    ): LinkedHashMap<String, String> {
        val out = LinkedHashMap<String, String>()
        headers.forEach { (k, v) ->
            val key = k.trim()
            val value = v.trim()
            val lk = key.lowercase()
            if (key.isEmpty() || value.isEmpty()) return@forEach
            if (lk in HOP_BY_HOP_HEADERS || lk in BROWSER_ONLY_HEADERS) return@forEach
            if (lk == "origin" || lk == "user-agent" || lk == "accept") return@forEach
            out[key] = value
        }
        if (rawUrl.isNotBlank() && isEmbedLike(rawUrl) &&
            out.keys.none { it.equals("X-Requested-With", ignoreCase = true) }
        ) {
            out["X-Requested-With"] = PlayerRuntimeConfig.packageMarker()
        }
        return out
    }

    /**
     * Alternate clean header profiles tried automatically when an upstream media host
     * answers 401/403/406/451. The winning profile is cached per host in [OrizonStreamClient].
     */
    fun fallbackProfilesForUrl(
        rawUrl: String,
        currentHeaders: Map<String, String> = emptyMap(),
    ): List<LinkedHashMap<String, String>> {
        val trimmed = rawUrl.trim()
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return emptyList()
        val scheme = uri.scheme?.lowercase().orEmpty()
        val host = uri.host.orEmpty()
        if ((scheme != "http" && scheme != "https") || host.isBlank()) return emptyList()

        val port = when (uri.port) {
            -1, 80, 443 -> ""
            else -> ":${uri.port}"
        }
        val origin = "$scheme://$host$port"
        val tokenPair = CdnTokenHeaders.refererOriginForUrl(trimmed)
        val ref = tokenPair?.first ?: "$origin/"
        val org = tokenPair?.second ?: origin

        val preserved = LinkedHashMap<String, String>()
        currentHeaders.forEach { (k, v) ->
            val lk = k.lowercase()
            if ((lk == "authorization" || lk == "nv-authorizations" || lk == "cookie") && v.isNotBlank()) {
                preserved[k] = v.trim()
            }
        }

        fun build(vararg pairs: Pair<String, String>): LinkedHashMap<String, String> {
            val map = LinkedHashMap<String, String>(preserved)
            pairs.forEach { (k, v) -> if (v.isNotBlank()) map[k] = v }
            return map
        }

        val candidates = listOf(
            // 1. Same-origin (or JWT) Referer + Origin with mobile Chrome UA.
            build(
                "User-Agent" to PlayerRuntimeConfig.pageUserAgent,
                "Referer" to ref,
                "Origin" to org,
                "Accept" to "*/*",
                "Accept-Language" to "en-US,en;q=0.9,sw;q=0.8",
            ),
            // 2. Clean mobile Chrome UA without Referer/Origin.
            build(
                "User-Agent" to PlayerRuntimeConfig.pageUserAgent,
                "Accept" to "*/*",
                "Accept-Language" to "en-US,en;q=0.9,sw;q=0.8",
            ),
            // 3. Native ExoPlayer UA (keeps JWT Referer/Origin if tokenized).
            build(
                "User-Agent" to EXO_USER_AGENT,
                "Accept" to "*/*",
                "Referer" to (if (tokenPair != null) ref else ""),
                "Origin" to (if (tokenPair != null) org else ""),
            ),
            // 4. Standard IPTV VLC UA (fixes strict Xtream / Flussonic panels).
            build(
                "User-Agent" to VLC_USER_AGENT,
                "Accept" to "*/*",
                "Referer" to (if (tokenPair != null) ref else ""),
                "Origin" to (if (tokenPair != null) org else ""),
            ),
            // 5. Native ExoPlayer UA + same-origin Referer/Origin.
            build(
                "User-Agent" to EXO_USER_AGENT,
                "Referer" to ref,
                "Origin" to org,
                "Accept" to "*/*",
            ),
            // 6. Mobile Chrome UA + Referer + app marker (app-gated media/watch endpoints).
            build(
                "User-Agent" to PlayerRuntimeConfig.pageUserAgent,
                "Referer" to ref,
                "X-Requested-With" to PlayerRuntimeConfig.packageMarker(),
                "Accept" to "*/*",
                "Accept-Language" to "en-US,en;q=0.9,sw;q=0.8",
            ),
        )

        fun sig(m: Map<String, String>): String {
            val clean = sanitizeForTransport(m)
            return clean.entries
                .map { it.key.lowercase() to it.value }
                .sortedBy { it.first }
                .joinToString("|") { "${it.first}=${it.second}" }
        }

        val seen = HashSet<String>()
        if (currentHeaders.isNotEmpty()) seen.add(sig(currentHeaders))
        val unique = ArrayList<LinkedHashMap<String, String>>(candidates.size)
        for (c in candidates) {
            if (seen.add(sig(c))) unique.add(c)
        }
        return unique
    }

    private fun canonicalName(name: String): String = when (name.lowercase()) {
        "referer" -> "Referer"
        "origin" -> "Origin"
        "user-agent" -> "User-Agent"
        "accept" -> "Accept"
        "accept-language" -> "Accept-Language"
        "authorization" -> "Authorization"
        "content-type" -> "Content-Type"
        "connection" -> "Connection"
        "x-requested-with" -> "X-Requested-With"
        "nv-authorizations" -> "nv-authorizations"
        else -> name
    }
}
