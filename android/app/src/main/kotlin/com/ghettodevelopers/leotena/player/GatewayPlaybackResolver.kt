package com.ghettodevelopers.leotena.player

import android.net.Uri
import android.util.Log
import com.ghettodevelopers.leotena.domain.model.ClearKey
import com.ghettodevelopers.leotena.domain.model.DrmData
import com.ghettodevelopers.leotena.domain.model.DrmType
import com.ghettodevelopers.leotena.domain.model.PlayerMode
import com.ghettodevelopers.leotena.domain.model.StreamSession
import com.ghettodevelopers.leotena.safeUrlForLogs
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Resolves PHP / embed gateway pages into a real manifest so ExoPlayer can play them.
 *
 * Order:
 * 1. Warm the embed page (cookies) and call its `player.php?...&api=1` JSON endpoint
 *    (`mpdPath` / `stream_url` + `licenseUrl` + `authXmlToken` + `clear_key`).
 * 2. Otherwise read the page HTML: XOR-encrypted payload, then any m3u8 / mpd URL in it.
 *
 * Requests identify as this app (own package id, browser user agent). Anything that cannot be
 * resolved returns null and the caller falls back to the WebView player.
 */
object GatewayPlaybackResolver {
    private const val TAG = "GatewayResolver"
    private const val CACHE_TTL_MS = 60_000L
    private const val MAX_API_ATTEMPTS = 3
    private const val MAX_BODY_CHARS = 512 * 1024

    /** Text some gateways return instead of the player when they reject the request. */
    private const val BLOCKED_PAGE_MARKER = "App Haijatambuliwa"

    private fun licenseAuthHeader(): String = PlayerRuntimeConfig.licenseAuthHeader

    private fun mediaUa(): String = PlayerRuntimeConfig.mediaUserAgent

    data class Resolved(
        val streamUrl: String,
        val licenseUrl: String = "",
        val authToken: String = "",
        val clearKeyRaw: String = "",
        val isHls: Boolean = false,
        val headers: Map<String, String> = emptyMap(),
        val drmType: DrmType? = null,
        val referer: String = "",
        val origin: String = "",
    )

    private data class CacheEntry(val resolved: Resolved, val expiresAtMs: Long)

    private val cache = ConcurrentHashMap<String, CacheEntry>()

    /** True for pages worth resolving before ExoPlayer (everything that is not direct media). */
    fun isResolvable(url: String): Boolean = StreamUrlClassifier.needsWebPlayer(url)

    fun resolve(session: StreamSession): Resolved? {
        val gatewayUrl = session.mpdUrl.trim()
        if (gatewayUrl.isEmpty()) return null

        cache[gatewayUrl]?.let { entry ->
            if (entry.expiresAtMs > System.currentTimeMillis()) {
                Log.d(TAG, "cache hit ${safeUrlForLogs(gatewayUrl)}")
                return entry.resolved
            }
            cache.remove(gatewayUrl)
        }

        resolveEmbedApi(gatewayUrl, session.headers)?.let { return remember(gatewayUrl, it) }

        if (!isResolvable(gatewayUrl)) return null

        val audioLang = session.preferredAudioLanguage.ifBlank { "sw" }
        val reqHeaders = PlaybackBrowserHeaders.buildForUrl(gatewayUrl, session.headers, audioLang)
        val html = fetchText(newCookieClient(), gatewayUrl, reqHeaders) ?: return null

        resolveEmbedApiFromHtml(gatewayUrl, html)?.let { return remember(gatewayUrl, it) }

        val encrypted = GatewayStreamExtractor.extract(html)
            ?: GatewayStreamExtractor.extractDrmFromHtml(html)
        if (encrypted != null && encrypted.streamUrl.lowercase().startsWith("http")) {
            return remember(gatewayUrl, buildResolvedFromHtml(gatewayUrl, encrypted, reqHeaders))
        }

        val manifest = ManifestUrlExtractor.extract(html, gatewayUrl)
        if (manifest != null) {
            return remember(gatewayUrl, buildResolvedFromManifest(gatewayUrl, manifest))
        }

        if (GatewayStreamExtractor.looksLikeHardBotChallenge(html)) {
            Log.w(TAG, "gateway page is a bot challenge with no stream payload")
        }
        return null
    }

    private fun remember(key: String, resolved: Resolved): Resolved {
        cache[key] = CacheEntry(resolved, System.currentTimeMillis() + CACHE_TTL_MS)
        return resolved
    }

    /** Apply a resolve onto the session. DRM only goes on the real manifest, not the embed URL. */
    fun toStreamSession(base: StreamSession, resolved: Resolved): StreamSession {
        val headers = LinkedHashMap(resolved.headers)
        if (resolved.referer.isNotEmpty()) headers["Referer"] = resolved.referer
        if (resolved.origin.isNotEmpty()) headers["Origin"] = resolved.origin
        val auth = resolved.authToken.trim()
        if (auth.isNotEmpty()) headers[licenseAuthHeader()] = auth

        val resolvedKeys: List<ClearKey> =
            if (resolved.clearKeyRaw.isNotBlank()) {
                StreamSessionBuilder.parseClearKeysFromGateway(resolved.clearKeyRaw)
            } else {
                emptyList()
            }

        var drm = resolved.drmType ?: DrmType.NONE
        if (drm == DrmType.NONE) {
            drm = when {
                resolvedKeys.isNotEmpty() -> DrmType.CLEARKEY
                resolved.licenseUrl.isNotBlank() -> DrmType.WIDEVINE
                else -> DrmType.NONE
            }
        }
        if (drm != DrmType.NONE && drm != DrmType.CLEARKEY && resolved.licenseUrl.isBlank()) {
            drm = DrmType.NONE
        }
        if (drm == DrmType.CLEARKEY && resolvedKeys.isEmpty()) drm = DrmType.NONE

        val drmHeaders = LinkedHashMap<String, String>()
        if (auth.isNotEmpty()) drmHeaders[licenseAuthHeader()] = auth

        // The page told us nothing about DRM: keep what the catalog already supplied for the
        // channel. The embed page's own request headers are not carried over to the manifest.
        if (drm == DrmType.NONE) {
            Log.i(TAG, "gateway resolved url=${safeUrlForLogs(resolved.streamUrl)} drm=catalog")
            return base.copy(
                mpdUrl = resolved.streamUrl,
                playerMode = PlayerMode.EXO,
                headers = headers,
            )
        }

        val drmData = when (drm) {
            DrmType.CLEARKEY -> DrmData(
                keys = resolvedKeys,
                headers = drmHeaders.takeIf { it.isNotEmpty() },
            )
            else -> DrmData(headers = drmHeaders.takeIf { it.isNotEmpty() })
        }

        Log.i(
            TAG,
            "gateway resolved drm=$drm url=${safeUrlForLogs(resolved.streamUrl)} " +
                "license=${resolved.licenseUrl.isNotBlank()} auth=${auth.isNotEmpty()}",
        )

        return base.copy(
            mpdUrl = resolved.streamUrl,
            licenseUrl = resolved.licenseUrl,
            token = auth.ifBlank { base.token },
            playerMode = PlayerMode.EXO,
            drmType = drm,
            drmData = drmData,
            headers = headers,
        )
    }

    /**
     * 1) GET the embed page (sets cookies)
     * 2) Discover the player.php API URL
     * 3) GET JSON → mpdPath / licenseUrl / authXmlToken
     */
    private fun resolveEmbedApi(
        gatewayUrl: String,
        sessionHeaders: Map<String, String> = emptyMap(),
    ): Resolved? {
        if (!isResolvable(gatewayUrl)) return null
        val client = newCookieClient()
        val headers = PlaybackHttpHeaders.merge(sessionHeaders, gatewayUrl)

        // A transient 502 on the warm page must not abort the resolve (the API URL can be
        // derived from ?app=&key=), so retry once and then carry on without the page.
        val pageHtml = fetchText(client, gatewayUrl, headers)
            ?: run {
                Thread.sleep(600)
                fetchText(client, gatewayUrl, headers)
            }
            ?: ""
        if (pageHtml.contains(BLOCKED_PAGE_MARKER, ignoreCase = true)) {
            Log.w(TAG, "gateway rejected the request url=${safeUrlForLogs(gatewayUrl)}")
            return null
        }
        // Some hosts answer the player URL itself with JSON (stream_url + clear_key).
        parseApiJson(pageHtml, gatewayUrl)?.let { return it }

        // v5/watch pages expose `var CFG = {...}` and POST to `/v5/api/handshake.php` for mpd + ck.
        resolveV5Handshake(client, gatewayUrl, pageHtml)?.let { return it }

        val apiUrl = findApiUrl(gatewayUrl, pageHtml)
        if (apiUrl == null) {
            // Try direct extraction from the already-fetched HTML before giving up to WebView.
            val extracted = GatewayStreamExtractor.extract(pageHtml)
                ?: GatewayStreamExtractor.extractDrmFromHtml(pageHtml)
            if (extracted != null && extracted.streamUrl.lowercase().startsWith("http")) {
                return buildResolvedFromHtml(gatewayUrl, extracted, headers)
            }
            ManifestUrlExtractor.extract(pageHtml, gatewayUrl)?.let { manifest ->
                return buildResolvedFromManifest(gatewayUrl, manifest)
            }
            return null
        }
        Log.i(TAG, "api=${safeUrlForLogs(apiUrl)}")

        val variants = apiHeaderVariants(headers, gatewayUrl)
        var lastError = ""
        for (attempt in 0 until MAX_API_ATTEMPTS) {
            // 401 "request rejected" / 502: rotate header sets (full embed Referer, origin-only
            // Referer, app marker only) — hosts gate on different combinations.
            val apiBody = fetchText(client, apiUrl, variants[attempt % variants.size])
            if (apiBody.isNullOrBlank()) {
                lastError = "empty body"
                if (attempt < MAX_API_ATTEMPTS - 1) Thread.sleep(1500L * (attempt + 1))
                continue
            }
            parseApiJson(apiBody, gatewayUrl)?.let { return it }

            val trimmed = apiBody.trim()
            if (!trimmed.startsWith("{")) return null
            lastError = try {
                val json = JSONObject(trimmed)
                json.optString("error").ifBlank { json.optString("message") }.take(120)
            } catch (_: Exception) {
                return null
            }
            val retryable = lastError.contains("429") ||
                lastError.contains("502") ||
                lastError.contains("rate", ignoreCase = true) ||
                lastError.contains("limekataliwa", ignoreCase = true)
            if (!retryable || attempt >= MAX_API_ATTEMPTS - 1) return null
            Log.w(TAG, "embed API busy, retry ${attempt + 1}: $lastError")
            Thread.sleep(2000L * (attempt + 1))
        }
        Log.e(TAG, "embed API: no stream after retries ($lastError)")
        return null
    }

    /**
     * Header sets for the `player.php?api=1` call: app marker + browser UA + Referer/Origin of
     * the embed page. Page-navigation fetch headers (Sec-Fetch-Dest: document …) are dropped —
     * this is an XHR.
     */
    private fun apiHeaderVariants(
        base: Map<String, String>,
        gatewayUrl: String,
    ): List<Map<String, String>> {
        val origin = originOf(gatewayUrl)
        val pkg = PlayerRuntimeConfig.packageMarker()
        val navOnly = setOf(
            "sec-fetch-dest", "sec-fetch-mode", "sec-fetch-site", "sec-fetch-user",
            "upgrade-insecure-requests",
        )
        fun clean(source: Map<String, String>): LinkedHashMap<String, String> {
            val out = LinkedHashMap<String, String>()
            source.forEach { (k, v) -> if (k.lowercase() !in navOnly && v.isNotBlank()) out[k] = v }
            listOf("accept", "x-requested-with", "referer", "origin").forEach { lk ->
                out.keys.filter { it.equals(lk, ignoreCase = true) }.forEach { out.remove(it) }
            }
            if (out.keys.none { it.equals("User-Agent", ignoreCase = true) }) {
                out["User-Agent"] = PlayerRuntimeConfig.pageUserAgent
            }
            out["Accept"] = "application/json, text/plain, */*"
            out["X-Requested-With"] = pkg
            return out
        }

        val full = clean(base).apply {
            put("Referer", gatewayUrl)
            if (origin.isNotEmpty()) put("Origin", origin)
        }
        val originOnly = clean(base).apply {
            if (origin.isNotEmpty()) {
                put("Referer", "$origin/")
                put("Origin", origin)
            }
        }
        return listOf(full, originOnly, clean(base))
    }

    private fun parseApiJson(body: String, gatewayUrl: String): Resolved? {
        return try {
            val trimmed = body.trim()
            if (!trimmed.startsWith("{")) return null
            val json = JSONObject(trimmed)
            if (!json.optBoolean("success", true) &&
                !json.optBoolean("ok", false) &&
                !json.has("mpd") &&
                !json.has("mpdPath") &&
                !json.has("stream_url") &&
                !json.has("streamUrl")
            ) {
                Log.w(TAG, "api error=${json.optString("error").take(120)}")
                return null
            }
            val mpd = json.optString("mpdPath").trim()
                .ifEmpty { json.optString("mpd").trim() }
                .ifEmpty { json.optString("stream_url").trim() }
                .ifEmpty { json.optString("streamUrl").trim() }
                .ifEmpty { json.optString("manifestUrl").trim() }
                .ifEmpty { json.optString("url").trim() }
            if (mpd.isEmpty() || !mpd.startsWith("http")) {
                Log.w(TAG, "api response has no stream url")
                return null
            }
            val license = json.optString("licenseUrl").trim()
                .ifEmpty { json.optString("license_url").trim() }
            val auth = json.optString("authXmlToken").trim()
                .ifEmpty { json.optString("authToken").trim() }
            val clearKey = json.optString("clear_key").trim()
                .ifEmpty { json.optString("clearKey").trim() }
                .ifEmpty { json.optString("ck").trim() }
            val drmRaw = json.optString("drmType").trim()
                .ifEmpty { json.optString("drm_type").trim() }
                .ifEmpty { "none" }
                .lowercase()
            val drm = when {
                clearKey.isNotEmpty() ||
                    drmRaw.contains("clearkey") ||
                    drmRaw.contains("clear_key") -> DrmType.CLEARKEY
                drmRaw.contains("widevine") || license.isNotEmpty() -> DrmType.WIDEVINE
                else -> DrmType.NONE
            }
            val (playHeaders, referer, origin) = mediaHeadersForResolved(gatewayUrl, mpd, auth)
            Log.i(TAG, "embed API resolved: ${safeUrlForLogs(mpd)} drm=$drm")
            Resolved(
                streamUrl = mpd,
                licenseUrl = license,
                authToken = auth,
                clearKeyRaw = clearKey,
                isHls = mpd.contains(".m3u8", ignoreCase = true) ||
                    mpd.contains("/stream.php", ignoreCase = true),
                headers = playHeaders,
                drmType = when {
                    drm == DrmType.CLEARKEY && clearKey.isEmpty() -> DrmType.NONE
                    drm == DrmType.WIDEVINE && license.isEmpty() -> DrmType.NONE
                    else -> drm
                },
                referer = referer,
                origin = origin,
            )
        } catch (e: Exception) {
            Log.w(TAG, "api parse failed: ${e.message}")
            null
        }
    }

    private fun findApiUrl(gatewayUrl: String, html: String): String? {
        val inline = Regex("""(?:__)?API_URL(?:__)?\s*=\s*["']([^"']+)["']""", RegexOption.IGNORE_CASE)
            .find(html)?.groupValues?.getOrNull(1)?.trim().orEmpty()
        if (inline.isNotEmpty()) return absolutize(gatewayUrl, unescapeJsonUrl(inline))

        val looksHtml = html.trimStart().startsWith("<") ||
            html.contains("<html", ignoreCase = true)
        val base = Uri.parse(gatewayUrl)
        val path = base.path.orEmpty().lowercase()
        if (path.contains("embed.php") || path.contains("player.php") || path.contains("watch.php")) {
            val channel = base.getQueryParameter("channel").orEmpty()
                .ifEmpty { base.getQueryParameter("ch").orEmpty() }
                .ifEmpty { base.getQueryParameter("id").orEmpty() }
            // Only re-hit gatewayUrl as JSON if we didn't already get an HTML document back.
            if (channel.isNotEmpty() && !looksHtml) return gatewayUrl
            val app = base.getQueryParameter("app").orEmpty()
            val key = base.getQueryParameter("key").orEmpty()
            if (app.isNotEmpty() && key.isNotEmpty()) {
                return base.buildUpon()
                    .path(base.path!!.replace(Regex("""(?i)embed\.php"""), "player.php"))
                    .clearQuery()
                    .appendQueryParameter("app", app)
                    .appendQueryParameter("key", key)
                    .appendQueryParameter("api", "1")
                    .appendQueryParameter("t", System.currentTimeMillis().toString())
                    .build()
                    .toString()
            }
        }

        val href = Regex(
            """(?:href|src)=["']([^"']*player\.php\?[^"']+)["']""",
            RegexOption.IGNORE_CASE,
        ).find(html)?.groupValues?.getOrNull(1)?.trim().orEmpty()
        if (href.isNotEmpty()) {
            val abs = absolutize(gatewayUrl, href)
            return if (abs.contains("api=")) {
                abs
            } else {
                Uri.parse(abs).buildUpon()
                    .appendQueryParameter("api", "1")
                    .appendQueryParameter("t", System.currentTimeMillis().toString())
                    .build()
                    .toString()
            }
        }
        return null
    }

    private fun unescapeJsonUrl(raw: String): String =
        raw.replace("\\u0026", "&").replace("\\/", "/")

    private fun absolutize(baseUrl: String, maybeRelative: String): String {
        val t = maybeRelative.trim()
        if (t.startsWith("http://") || t.startsWith("https://")) return t
        val base = Uri.parse(baseUrl)
        return if (t.startsWith("/")) {
            "${base.scheme}://${base.authority}$t"
        } else {
            val parent = base.path?.substringBeforeLast('/') ?: ""
            "${base.scheme}://${base.authority}$parent/$t"
        }
    }

    /** Page did not expose the API URL: read app/key out of the HTML and call player.php. */
    private fun resolveEmbedApiFromHtml(playerUrl: String, html: String?): Resolved? {
        val parsed = runCatching { Uri.parse(playerUrl) }.getOrNull() ?: return null
        val appKey = extractAppKey(parsed, html) ?: return null
        val origin = originOf(playerUrl)
        if (origin.isEmpty()) return null
        val apiUrl =
            "$origin/player.php?app=${Uri.encode(appKey.first)}&key=${Uri.encode(appKey.second)}&api=1"
        val hdrs = linkedMapOf(
            "User-Agent" to PlayerRuntimeConfig.pageUserAgent,
            "Accept" to "application/json",
            "X-Requested-With" to PlayerRuntimeConfig.packageMarker(),
            "Referer" to "$origin/",
        )
        val body = fetchText(newCookieClient(), apiUrl, hdrs) ?: return null
        return parseApiJson(body, playerUrl)
    }

    private fun extractAppKey(parsed: Uri, html: String?): Pair<String, String>? {
        var app = parsed.getQueryParameter("app")?.trim().orEmpty()
        var key = parsed.getQueryParameter("key")?.trim().orEmpty()
        val path = (parsed.path ?: "").lowercase()
        val isEmbedPhp = path.endsWith("embed.php")
        val isPlayerPhp = path.endsWith("player.php")

        if ((app.isEmpty() || key.isEmpty()) && !html.isNullOrBlank()) {
            if (app.isEmpty()) app = pickHtmlParam(html, "app")
            if (key.isEmpty()) key = pickHtmlParam(html, "key")
        }
        if (app.isEmpty() || key.isEmpty()) return null
        if (!isEmbedPhp && !isPlayerPhp && html == null && !path.contains(".php")) return null
        return app to key
    }

    private fun pickHtmlParam(html: String, name: String): String {
        val patterns = when (name.lowercase()) {
            "app" -> listOf(
                Regex("""[?&]app=([^&'"\s<>]+)""", RegexOption.IGNORE_CASE),
                Regex("""['"]app['"]\s*:\s*['"]?([^'",\s}]+)['"]?""", RegexOption.IGNORE_CASE),
            )
            "key" -> listOf(
                Regex("""[?&]key=([^&'"\s<>]+)""", RegexOption.IGNORE_CASE),
                Regex("""['"]key['"]\s*:\s*['"]([^'"]+)['"]""", RegexOption.IGNORE_CASE),
            )
            else -> emptyList()
        }
        for (re in patterns) {
            val v = re.find(html)?.groupValues?.getOrNull(1)?.trim().orEmpty()
            if (v.isNotEmpty()) return v
        }
        return ""
    }

    private fun originOf(url: String): String {
        val uri = runCatching { Uri.parse(url) }.getOrNull() ?: return ""
        val host = uri.host?.takeIf { it.isNotBlank() } ?: return ""
        val scheme = uri.scheme?.takeIf { it.isNotBlank() } ?: "https"
        val port = when (val p = uri.port) {
            -1, 80, 443 -> ""
            else -> ":$p"
        }
        return "$scheme://$host$port"
    }

    private fun sameHost(a: String, b: String): Boolean {
        val ua = runCatching { Uri.parse(a.trim()) }.getOrNull() ?: return false
        val ub = runCatching { Uri.parse(b.trim()) }.getOrNull() ?: return false
        val ha = ua.host?.lowercase().orEmpty()
        val hb = ub.host?.lowercase().orEmpty()
        if (ha.isEmpty() || hb.isEmpty()) return false
        return ha == hb
    }

    /**
     * Builds media headers for a resolved stream URL without leaking the gateway's
     * Referer/Origin onto third-party CDNs (e.g. cdn77 returns 403 when given a
     * foreign gateway Referer/Origin).
     */
    private fun mediaHeadersForResolved(
        gatewayUrl: String,
        streamUrl: String,
        authToken: String = "",
    ): Triple<LinkedHashMap<String, String>, String, String> {
        val headers = linkedMapOf(
            "User-Agent" to PlayerRuntimeConfig.pageUserAgent,
            "Accept" to "*/*",
        )
        var referer = ""
        var origin = ""
        val tokenPair = CdnTokenHeaders.refererOriginForUrl(streamUrl)
        if (tokenPair != null) {
            referer = tokenPair.first
            origin = tokenPair.second
            headers["Referer"] = referer
            headers["Origin"] = origin
        } else if (sameHost(gatewayUrl, streamUrl)) {
            origin = originOf(gatewayUrl)
            if (origin.isNotEmpty()) {
                referer = "$origin/"
                headers["Referer"] = referer
                headers["Origin"] = origin
            }
        }
        if (authToken.isNotEmpty()) headers[licenseAuthHeader()] = authToken
        return Triple(headers, referer, origin)
    }

    private fun buildResolvedFromManifest(
        gatewayUrl: String,
        manifest: ManifestExtracted,
    ): Resolved {
        val (headers, referer, origin) = mediaHeadersForResolved(gatewayUrl, manifest.url)
        return Resolved(
            streamUrl = manifest.url,
            isHls = manifest.isHls,
            headers = headers,
            referer = referer,
            origin = origin,
        )
    }

    /**
     * Resolves `/v5/watch/...` pages that embed `var CFG = { cid, slug, exp, pkg, st }`
     * and POST it to `/v5/api/handshake.php` to obtain `{ ok: true, mpd, ck }`.
     */
    private fun resolveV5Handshake(
        client: OkHttpClient,
        gatewayUrl: String,
        html: String,
    ): Resolved? {
        if (!html.contains("handshake.php", ignoreCase = true)) return null
        val cfgBody = Regex("""var\s+CFG\s*=\s*\{([\s\S]*?)\}""")
            .find(html)?.groupValues?.getOrNull(1) ?: return null
        val json = JSONObject()
        Regex("""([A-Za-z0-9_]+)\s*:\s*(?:"([^"]*)"|'([^']*)'|(\d+))""")
            .findAll(cfgBody)
            .forEach { m ->
                val k = m.groupValues[1]
                val strVal = m.groupValues[2].ifEmpty { m.groupValues[3] }
                val numVal = m.groupValues[4]
                if (numVal.isNotEmpty()) {
                    json.put(k, numVal.toLongOrNull() ?: numVal)
                } else {
                    json.put(k, strVal)
                }
            }
        if (json.length() == 0) return null

        val handshakePath = Regex("""fetch\(\s*['"]([^'"]*handshake\.php[^'"]*)['"]""")
            .find(html)?.groupValues?.getOrNull(1)?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: "/v5/api/handshake.php"
        val handshakeUrl = absolutize(gatewayUrl, handshakePath)
        val origin = originOf(gatewayUrl)
        val reqHeaders = linkedMapOf(
            "User-Agent" to PlayerRuntimeConfig.pageUserAgent,
            "Accept" to "application/json",
            "X-Requested-With" to PlayerRuntimeConfig.packageMarker(),
            "Referer" to gatewayUrl,
        )
        if (origin.isNotEmpty()) reqHeaders["Origin"] = origin

        val body = postJson(client, handshakeUrl, json.toString(), reqHeaders) ?: return null
        return parseApiJson(body, gatewayUrl)
    }

    private fun buildResolvedFromHtml(
        gatewayUrl: String,
        extracted: GatewayExtracted,
        reqHeaders: Map<String, String>,
    ): Resolved {
        val (merged, referer, origin) = mediaHeadersForResolved(
            gatewayUrl,
            extracted.streamUrl,
            extracted.authToken,
        )
        val license = extracted.licenseUrl
        val drm = when {
            license.isNotBlank() -> DrmType.WIDEVINE
            extracted.clearKeyRaw.isNotBlank() -> DrmType.CLEARKEY
            else -> null
        }
        Log.i(TAG, "extracted stream from gateway page (${safeUrlForLogs(gatewayUrl)})")
        return Resolved(
            streamUrl = extracted.streamUrl,
            licenseUrl = license,
            authToken = extracted.authToken,
            clearKeyRaw = extracted.clearKeyRaw,
            isHls = extracted.isHls,
            headers = merged.filterValues { it.isNotEmpty() },
            drmType = drm,
            referer = referer,
            origin = origin,
        )
    }

    private fun fetchText(
        client: OkHttpClient,
        url: String,
        headers: Map<String, String>,
    ): String? {
        return try {
            val req = Request.Builder().url(url).get()
            val clean = PlaybackHttpHeaders.sanitizeForTransport(headers)
            clean.forEach { (k, v) -> if (v.isNotBlank()) req.header(k, v) }
            if (clean.keys.none { it.equals("User-Agent", ignoreCase = true) }) {
                req.header("User-Agent", OrizonStreamClient.USER_AGENT)
            }
            client.newCall(req.build()).execute().use { resp ->
                val body = resp.body?.string().orEmpty().take(MAX_BODY_CHARS)
                if (!resp.isSuccessful) {
                    Log.w(TAG, "HTTP ${resp.code} url=${safeUrlForLogs(url)}")
                    // Let JSON error bodies through so the caller can classify retryable errors.
                    return if (body.trim().startsWith("{")) body else null
                }
                body
            }
        } catch (e: Exception) {
            Log.w(TAG, "fetch failed url=${safeUrlForLogs(url)}: ${e.message}")
            null
        }
    }

    private fun postJson(
        client: OkHttpClient,
        url: String,
        jsonBody: String,
        headers: Map<String, String>,
    ): String? {
        return try {
            val mediaType = "application/json; charset=utf-8".toMediaType()
            val req = Request.Builder()
                .url(url)
                .post(jsonBody.toRequestBody(mediaType))
            val clean = PlaybackHttpHeaders.sanitizeForTransport(headers)
            clean.forEach { (k, v) ->
                if (v.isNotBlank() && !k.equals("Content-Type", ignoreCase = true)) {
                    req.header(k, v)
                }
            }
            if (clean.keys.none { it.equals("User-Agent", ignoreCase = true) }) {
                req.header("User-Agent", OrizonStreamClient.USER_AGENT)
            }
            client.newCall(req.build()).execute().use { resp ->
                val body = resp.body?.string().orEmpty().take(MAX_BODY_CHARS)
                if (!resp.isSuccessful) {
                    Log.w(TAG, "POST HTTP ${resp.code} url=${safeUrlForLogs(url)}")
                    return if (body.trim().startsWith("{")) body else null
                }
                body
            }
        } catch (e: Exception) {
            Log.w(TAG, "post failed url=${safeUrlForLogs(url)}: ${e.message}")
            null
        }
    }

    private fun newCookieClient(): OkHttpClient {
        val jar = object : CookieJar {
            private val store = ConcurrentHashMap<String, List<Cookie>>()
            override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
                store[url.host] = cookies
            }

            override fun loadForRequest(url: HttpUrl): List<Cookie> = store[url.host].orEmpty()
        }
        return OrizonStreamClient.okHttpClient.newBuilder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .writeTimeout(15, TimeUnit.SECONDS)
            .cookieJar(jar)
            .build()
    }
}
