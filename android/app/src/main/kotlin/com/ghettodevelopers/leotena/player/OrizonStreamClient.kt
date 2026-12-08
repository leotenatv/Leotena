package com.ghettodevelopers.leotena.player

import android.util.Log
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import com.ghettodevelopers.leotena.safeUrlForLogs
import okhttp3.ConnectionPool
import okhttp3.Dispatcher
import okhttp3.Dns
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.net.Inet4Address
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Stream HTTP stack (`streamOkHttpClient` + OkHttpDataSource).
 * Includes:
 * - Short-TTL IPv4-first DNS cache (eliminates per-segment DNS stalls)
 * - Persistent connection pooling & high per-host concurrency
 * - Automatic 401/403/406/451 header-profile fallback with per-host winning cache
 * - Seamless HLS playlist sequence stitching
 */
object OrizonStreamClient {
    private const val TAG = "OrizonStreamClient"

    const val USER_AGENT =
        "Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36"

    private const val CONNECT_TIMEOUT_SEC = 8L
    // Live HTTP stays open. A short read timeout closes the socket during a
    // brief upstream pause and the player restarts — that is a scratch.
    private const val READ_TIMEOUT_SEC = 35L
    private const val WRITE_TIMEOUT_SEC = 20L

    private const val HOST_PROFILE_TTL_MS = 30 * 60_000L
    private const val DNS_CACHE_TTL_MS = 90_000L

    private val RETRYABLE_AUTH_CODES = setOf(401, 403, 406, 451)
    private val PRESERVED_REQUEST_HEADERS = setOf(
        "range",
        "if-none-match",
        "if-modified-since",
        "authorization",
        "nv-authorizations",
        "cookie",
    )

    private data class CachedHostHeaders(
        val headers: Map<String, String>,
        val expiresAtMs: Long,
    )

    private data class CachedDnsEntry(
        val addresses: List<InetAddress>,
        val expiresAtMs: Long,
    )

    private val hostHeaderCache = ConcurrentHashMap<String, CachedHostHeaders>()
    private val dnsCache = ConcurrentHashMap<String, CachedDnsEntry>()

    private fun hostKey(url: HttpUrl): String = "${url.scheme}://${url.host.lowercase()}:${url.port}"

    private val fastDns = object : Dns {
        override fun lookup(hostname: String): List<InetAddress> {
            val key = hostname.lowercase()
            val now = System.currentTimeMillis()
            dnsCache[key]?.let { cached ->
                if (cached.expiresAtMs > now && cached.addresses.isNotEmpty()) {
                    return cached.addresses
                }
            }
            val resolved = Dns.SYSTEM.lookup(hostname)
            // Prefer IPv4 first so broken IPv6 routes on mobile hotspots do not stall connect.
            val ordered = resolved.sortedBy { if (it is Inet4Address) 0 else 1 }
            if (ordered.isNotEmpty()) {
                dnsCache[key] = CachedDnsEntry(ordered, now + DNS_CACHE_TTL_MS)
            }
            return ordered
        }
    }

    /**
     * Automatically adapts HTTP headers when a media CDN or IPTV panel returns 401/403/406/451
     * and caches the winning header profile per host so every subsequent segment loads on the
     * very first try with zero extra latency.
     */
    private val adaptiveHeaderInterceptor = Interceptor { chain ->
        val original = chain.request()
        val method = original.method.uppercase()
        val urlStr = original.url.toString()

        // Only adapt GET/HEAD media fetches; never mutate DRM license POSTs or gateway HTML pages.
        if ((method != "GET" && method != "HEAD") ||
            StreamUrlClassifier.shouldUseWebViewForUrl(urlStr)
        ) {
            return@Interceptor chain.proceed(original)
        }

        val initialKey = hostKey(original.url)
        val cached = hostHeaderCache[initialKey]?.takeIf { it.expiresAtMs > System.currentTimeMillis() }
        val firstRequest = if (cached != null) {
            rebuildWithHeaders(original, original.url, cached.headers)
        } else {
            original
        }

        var response = chain.proceed(firstRequest)
        if (response.code !in RETRYABLE_AUTH_CODES) {
            return@Interceptor response
        }

        // If a cached profile stopped working, evict it before trying fallbacks.
        if (cached != null) {
            hostHeaderCache.remove(initialKey)
        }

        // Retry against the final URL (after any cross-host redirect) so stale origin/referer
        // from an upstream redirector does not poison the target CDN.
        val targetUrl = response.request.url
        val targetUrlStr = targetUrl.toString()
        val currentHeaders = linkedMapOf<String, String>()
        for (i in 0 until response.request.headers.size) {
            currentHeaders[response.request.headers.name(i)] = response.request.headers.value(i)
        }

        val fallbacks = PlaybackHttpHeaders.fallbackProfilesForUrl(targetUrlStr, currentHeaders)
        if (fallbacks.isEmpty()) {
            return@Interceptor response
        }

        var lastResponse: Response = response
        for (profile in fallbacks) {
            try {
                lastResponse.close()
            } catch (_: Exception) {
            }
            val retryReq = rebuildWithHeaders(original, targetUrl, profile)
            val attempt = try {
                chain.proceed(retryReq)
            } catch (_: Exception) {
                continue
            }
            if (attempt.isSuccessful) {
                val expires = System.currentTimeMillis() + HOST_PROFILE_TTL_MS
                val entry = CachedHostHeaders(profile, expires)
                hostHeaderCache[hostKey(attempt.request.url)] = entry
                hostHeaderCache[hostKey(targetUrl)] = entry
                if (hostKey(targetUrl) == initialKey) {
                    hostHeaderCache[initialKey] = entry
                }
                Log.i(TAG, "header fallback succeeded (${attempt.code}) for ${safeUrlForLogs(targetUrlStr)}")
                return@Interceptor attempt
            }
            lastResponse = attempt
            if (attempt.code !in RETRYABLE_AUTH_CODES) {
                return@Interceptor attempt
            }
        }
        lastResponse
    }

    private fun rebuildWithHeaders(
        original: Request,
        targetUrl: HttpUrl,
        profile: Map<String, String>,
    ): Request {
        val builder = original.newBuilder().url(targetUrl)
        // Strip old headers except transport-critical / auth / range headers.
        val existingNames = original.headers.names().toList()
        for (name in existingNames) {
            if (name.lowercase() !in PRESERVED_REQUEST_HEADERS) {
                builder.removeHeader(name)
            }
        }
        val clean = PlaybackHttpHeaders.sanitizeForTransport(profile)
        for ((k, v) in clean) {
            if (k.lowercase() in PRESERVED_REQUEST_HEADERS && original.header(k) != null) continue
            builder.header(k, v)
        }
        return builder.build()
    }

    val okHttpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .dns(fastDns)
            .connectTimeout(CONNECT_TIMEOUT_SEC, TimeUnit.SECONDS)
            .readTimeout(READ_TIMEOUT_SEC, TimeUnit.SECONDS)
            .writeTimeout(WRITE_TIMEOUT_SEC, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            .followRedirects(true)
            .followSslRedirects(true)
            // Reuse sockets across playlist/segment/DRM fetches (no TLS handshake per segment).
            .connectionPool(ConnectionPool(16, 5, TimeUnit.MINUTES))
            .dispatcher(
                Dispatcher().apply {
                    maxRequests = 96
                    maxRequestsPerHost = 24
                },
            )
            .addInterceptor(adaptiveHeaderInterceptor)
            .addInterceptor { chain ->
                HlsPlaylistStitcher.maybeRewrite(chain.proceed(chain.request()))
            }
            .build()
    }

    private val warmExecutor = Executors.newFixedThreadPool(2) { r ->
        Thread(r, "orizon-preconnect").apply { isDaemon = true }
    }

    /**
     * Opens DNS + TCP + TLS connection to the stream host ahead of time so the player's first
     * manifest request reuses the warm socket from the pool instead of paying the handshake.
     */
    fun preconnect(url: String) {
        val httpUrl = url.trim().toHttpUrlOrNull() ?: return
        if (httpUrl.scheme != "http" && httpUrl.scheme != "https") return
        warmExecutor.execute {
            try {
                // Warm DNS cache first.
                fastDns.lookup(httpUrl.host)
                val root = httpUrl.newBuilder().encodedPath("/").query(null).fragment(null).build()
                val req = Request.Builder()
                    .url(root)
                    .head()
                    .header("User-Agent", USER_AGENT)
                    .build()
                okHttpClient.newBuilder()
                    .connectTimeout(4, TimeUnit.SECONDS)
                    .readTimeout(3, TimeUnit.SECONDS)
                    .build()
                    .newCall(req)
                    .execute()
                    .close()
            } catch (_: Exception) {
                // Best effort only.
            }
        }
    }

    fun dataSourceFactory(headers: Map<String, String>): HttpDataSource.Factory {
        val clean = PlaybackHttpHeaders.sanitizeForTransport(headers)
        val userAgent = clean.entries
            .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
            ?.value
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: USER_AGENT
        return OkHttpDataSource.Factory(okHttpClient)
            .setUserAgent(userAgent)
            .setDefaultRequestProperties(clean)
    }
}
