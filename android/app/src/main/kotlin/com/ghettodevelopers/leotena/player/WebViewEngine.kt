package com.ghettodevelopers.leotena.player

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.webkit.CookieManager
import android.webkit.WebView
import android.webkit.WebViewClient
import com.ghettodevelopers.leotena.domain.model.PlaybackState
import com.ghettodevelopers.leotena.safeUrlForLogs
import com.ghettodevelopers.leotena.domain.model.StreamQuality
import com.ghettodevelopers.leotena.domain.model.StreamSession

/**
 * WebView engine for PHP / gateway pages. Quality and audio are applied via
 * [GatewayPlaybackJs] against in-page Shaka / hls.js players.
 */
class WebViewEngine(
    private val context: Context,
    private val onPlaybackStateChanged: (PlaybackState) -> Unit,
    private val onError: (String) -> Unit,
) {
    private var webView: WebView? = null
    private var currentSession: StreamSession? = null
    private var jsInterface: WebViewJsInterface? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private var playbackStarted = false
    private var playbackApisInjected = false
    private var userPickedQuality = false
    private var selectedQuality: StreamQuality = StreamQuality.QUALITY_360P
    private var preferredAudioLanguage = "sw"
    private var lastLoadedAudioLanguage = ""
    private var audioLanguageConfirmed = false
    private var pageLoadGeneration = 0
    private var pageFinishRunnable: Runnable? = null
    private val pendingRunnables = mutableListOf<Runnable>()
    private var pageReadyPolls = 0
    private var zoomMode: String = "contain"
    private var autoReloadAttempts = 0
    private var videoPlayingConfirmed = false

    companion object {
        private const val TAG = "EaMaxAudio"
        private const val QUALITY_TAG = "EaMaxQuality"
        private const val MAX_AUTO_RELOADS = 2
        private const val STALL_RELOAD_MS = 6_000L
    }

    private fun shouldUseWebView(url: String): Boolean {
        val u = url.trim().lowercase()
        if (StreamUrlClassifier.shouldUseWebViewForUrl(url)) return true
        return u.contains(".php") || u.contains(".html") ||
            (u.startsWith("http") && !u.contains(".mpd") && !u.contains(".m3u8"))
    }

    private fun acceptLanguageFor(lang: String): String =
        if (lang == "en") "en-US,en;q=0.9,sw;q=0.8" else "sw-TZ,sw;q=0.9,en;q=0.8"

    private fun resolveUserAgent(session: StreamSession): String {
        val merged = PlaybackHttpHeaders.merge(session.headers, session.mpdUrl)
        return merged.entries
            .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
            ?.value
            ?.takeIf { it.isNotBlank() }
            ?: GatewayWebViewHelper.browserUserAgent(context)
    }

    private fun buildLoadHeaders(
        session: StreamSession,
        audioLang: String = preferredAudioLanguage,
    ): Map<String, String> {
        val lang = normalizeAudioLanguage(audioLang)
        val h = PlaybackHttpHeaders.merge(session.headers, session.mpdUrl)
        if (session.token.isNotBlank() &&
            !h.keys.any { it.equals("Authorization", ignoreCase = true) }
        ) {
            h["Authorization"] = "Bearer ${session.token}"
        }
        h["Accept-Language"] = acceptLanguageFor(lang)
        return PlaybackHttpHeaders.sanitizeForWebView(h, session.mpdUrl)
    }

    fun initialize(streamSession: StreamSession) {
        currentSession = streamSession
        playbackStarted = false
        playbackApisInjected = false
        userPickedQuality = false
        autoReloadAttempts = 0
        videoPlayingConfirmed = false
        preferredAudioLanguage = normalizeAudioLanguage(streamSession.preferredAudioLanguage)
        lastLoadedAudioLanguage = preferredAudioLanguage
        cancelPendingRunnables()

        val url = streamSession.mpdUrl
        val headers = buildLoadHeaders(streamSession, preferredAudioLanguage)
        val isExternalWebPage = shouldUseWebView(url)

        Log.d(TAG, "initialize url=${safeUrlForLogs(url)} audio=$preferredAudioLanguage " +
            "Accept-Language=${headers["Accept-Language"]}")

        try {
            val ua = resolveUserAgent(streamSession)
            webView = WebView(context).apply {
                GatewayWebViewHelper.applySettings(this, context, ua)

                webViewClient = object : WebViewClient() {
                    override fun onPageStarted(
                        view: WebView?,
                        startedUrl: String?,
                        favicon: android.graphics.Bitmap?,
                    ) {
                        pageLoadGeneration++
                        pageFinishRunnable?.let { mainHandler.removeCallbacks(it) }
                        pageFinishRunnable = null
                        playbackStarted = false
                        playbackApisInjected = false
                        audioLanguageConfirmed = false
                        videoPlayingConfirmed = false
                        onPlaybackStateChanged(PlaybackState.BUFFERING)
                        scheduleStallWatchdog(pageLoadGeneration)
                    }

                    override fun onPageFinished(view: WebView?, finishedUrl: String?) {
                        super.onPageFinished(view, finishedUrl)
                        if (!isExternalWebPage) return
                        schedulePageReadyPoll()
                    }

                    override fun onReceivedError(
                        view: WebView?,
                        request: android.webkit.WebResourceRequest?,
                        error: android.webkit.WebResourceError?,
                    ) {
                        if (request?.isForMainFrame == true) {
                            Log.e(TAG, "main frame error: ${error?.description} url=${safeUrlForLogs(request.url.toString())}")
                        }
                    }

                    override fun onReceivedHttpError(
                        view: WebView?,
                        request: android.webkit.WebResourceRequest?,
                        errorResponse: android.webkit.WebResourceResponse?,
                    ) {
                        if (request?.isForMainFrame == true) {
                            Log.w(
                                TAG,
                                "HTTP ${errorResponse?.statusCode} url=${safeUrlForLogs(request.url.toString())}",
                            )
                        }
                    }
                }

                webChromeClient = GatewayWebViewHelper.createChromeClient(this) { msg ->
                    Log.d(
                        "ShakaConsole",
                        "[${msg?.messageLevel()}] ${msg?.message()} — ${msg?.sourceId()}:${msg?.lineNumber()}",
                    )
                }

                jsInterface = WebViewJsInterface(
                    onPlaybackStateChanged = onPlaybackStateChanged,
                    onError = onError,
                    onAudioProbe = { wanted, applied ->
                        if (applied && wanted == preferredAudioLanguage) {
                            audioLanguageConfirmed = true
                        }
                    },
                    onQualityProbe = { wanted, maxH, activeH, applied ->
                        if (applied) {
                            Log.d(QUALITY_TAG, "quality confirmed wanted=$wanted maxH=$maxH activeH=$activeH")
                        }
                    },
                )
                addJavascriptInterface(jsInterface!!, "ShakaPlayerBridge")
            }

            val wv = webView ?: return
            wv.settings.userAgentString = ua
            if (isExternalWebPage) {
                Log.d(TAG, "load gateway ua=${ua.take(80)}")
                wv.loadUrl(url, headers)
                onPlaybackStateChanged(PlaybackState.BUFFERING)
            } else {
                wv.loadUrl("about:blank")
            }
        } catch (e: Exception) {
            onError("Failed to initialize WebView: ${e.message}")
        }
    }

    private fun schedulePageReadyPoll() {
        pageReadyPolls = 0
        pollPageReady()
    }

    private fun pollPageReady() {
        val w = webView ?: return
        val gen = pageLoadGeneration
        w.evaluateJavascript(GatewayWebViewHelper.PAGE_PROBE_JS) { raw ->
            if (gen != pageLoadGeneration) return@evaluateJavascript
            val state = raw?.trim()?.trim('"') ?: "waiting"
            Log.d(TAG, "page probe=$state poll=$pageReadyPolls")
            when (state) {
                "video" -> handlePageReady()
                "captcha" -> {
                    // Hide spinner so user can interact with any verification widget.
                    onPlaybackStateChanged(PlaybackState.PAUSED)
                    pageReadyPolls++
                    if (pageReadyPolls < 90) {
                        postDelayed({ pollPageReady() }, 1000L)
                    } else {
                        Log.w(TAG, "reCAPTCHA still visible after timeout — continuing anyway")
                        handlePageReady()
                    }
                }
                else -> {
                    pageReadyPolls++
                    if (pageReadyPolls < 45) {
                        postDelayed({ pollPageReady() }, 700L)
                    } else {
                        handlePageReady()
                    }
                }
            }
        }
    }

    private fun handlePageReady() {
        Log.d(TAG, "page ready audio=$preferredAudioLanguage")
        ensurePlaybackApisInjected()
        injectZoomCss()
        nudgeVideoPlay()
        listOf(500L, 1500L, 3000L).forEach { delayMs ->
            postDelayed({
                if (!videoPlayingConfirmed) nudgeVideoPlay()
            }, delayMs)
        }
        applyQualityAfterPageLoad()
        audioLanguageConfirmed = false
        applyAudioLanguageJs(preferredAudioLanguage, scheduleRetries = true)
        onPlaybackStateChanged(PlaybackState.PLAYING)
        playbackStarted = true
        probeVideoActuallyPlaying(pageLoadGeneration)
    }

    private fun probeVideoActuallyPlaying(gen: Int) {
        val w = webView ?: return
        if (gen != pageLoadGeneration || videoPlayingConfirmed) return
        val checkJs = "(function(){" +
            "function chk(d){" +
            "try{var v=d.querySelector('video');if(v&&v.readyState>=2&&!v.paused&&v.currentTime>0)return 'playing';}catch(e){}" +
            "var fs=d.querySelectorAll('iframe');for(var i=0;i<fs.length;i++){try{var id=fs[i].contentDocument||fs[i].contentWindow.document;if(id&&chk(id)==='playing')return 'playing';}catch(e){}}" +
            "return 'waiting';" +
            "}return chk(document);})();"
        w.evaluateJavascript(checkJs) { raw ->
            if (gen != pageLoadGeneration) return@evaluateJavascript
            if (raw?.trim()?.trim('"') == "playing") {
                videoPlayingConfirmed = true
                onPlaybackStateChanged(PlaybackState.PLAYING)
            } else {
                postDelayed({ probeVideoActuallyPlaying(gen) }, 1000L)
            }
        }
    }

    /**
     * Auto-reloads inside the player when a first-hit gateway session/cookie stalls,
     * eliminating the need to exit the player and tap the channel a second time.
     */
    private fun scheduleStallWatchdog(gen: Int) {
        postDelayed({
            if (gen != pageLoadGeneration || videoPlayingConfirmed) return@postDelayed
            if (autoReloadAttempts >= MAX_AUTO_RELOADS) return@postDelayed
            val w = webView ?: return@postDelayed
            val session = currentSession ?: return@postDelayed
            val probeJs = "(function(){" +
                "try{" +
                "if(document.querySelector('iframe[src*=\"recaptcha\"],iframe[src*=\"google.com/recaptcha\"],.g-recaptcha,[data-sitekey]'))return 'captcha';" +
                "var v=document.querySelector('video');" +
                "if(v&&v.readyState>=2&&!v.paused&&v.currentTime>0)return 'playing';" +
                "return v?'stalled':'waiting';" +
                "}catch(e){return 'waiting';}" +
                "})();"
            w.evaluateJavascript(probeJs) { raw ->
                if (gen != pageLoadGeneration || videoPlayingConfirmed) return@evaluateJavascript
                val state = raw?.trim()?.trim('"') ?: "waiting"
                if (state == "captcha") return@evaluateJavascript
                if (state == "playing") {
                    videoPlayingConfirmed = true
                    onPlaybackStateChanged(PlaybackState.PLAYING)
                    return@evaluateJavascript
                }
                autoReloadAttempts += 1
                Log.w(TAG, "first-load stall ($state) — auto-reloading in-place ($autoReloadAttempts/$MAX_AUTO_RELOADS)")
                try {
                    CookieManager.getInstance().flush()
                } catch (_: Exception) {
                }
                val headers = buildLoadHeaders(session, preferredAudioLanguage)
                w.loadUrl(session.mpdUrl, headers)
            }
        }, STALL_RELOAD_MS)
    }

    fun setZoomMode(mode: String) {
        zoomMode = when (mode.lowercase().trim()) {
            "fill", "cover", "zoom" -> "fill"
            "stretched", "stretch" -> "stretched"
            "normal", "fit" -> "normal"
            else -> "contain"
        }
        injectZoomCss()
    }

    private fun injectZoomCss() {
        val w = webView ?: return
        val js = GatewayWebViewHelper.zoomVideoJs(zoomMode)
        w.evaluateJavascript(js, null)
        listOf(800L, 2000L, 5000L).forEach { delayMs ->
            postDelayed({ w.evaluateJavascript(GatewayWebViewHelper.zoomVideoJs(zoomMode), null) }, delayMs)
        }
    }

    private fun injectContainVideoCss() {
        injectZoomCss()
    }

    fun play() = nudgeVideoPlay()

    fun pauseForHandoff() {
        pause()
        webView?.onPause()
        webView?.pauseTimers()
    }

    fun resumeAfterHandoff() {
        webView?.onResume()
        webView?.resumeTimers()
        if (playbackStarted) play()
    }

    fun pause() {
        webView?.evaluateJavascript(
            "(function(){try{var v=document.querySelector('video');if(v)v.pause();}catch(e){}})();",
            null,
        )
    }

    fun isPlaying(): Boolean = playbackStarted

    private fun nudgeVideoPlay() {
        webView?.evaluateJavascript(
            "(function(){" +
                "function playIn(doc){" +
                "try{" +
                "var ov=doc.getElementById('playButtonOverlay');" +
                "if(ov&&!ov.classList.contains('hidden')){try{ov.click();}catch(e0){}}" +
                "var v=doc.querySelector('video');" +
                "if(v){if(v.paused){var p=v.play();if(p&&p.catch)p.catch(function(){});}return true;}" +
                "}catch(e){}" +
                "var iframes=doc.querySelectorAll('iframe');" +
                "for(var i=0;i<iframes.length;i++){try{var d=iframes[i].contentDocument||iframes[i].contentWindow.document;if(d&&playIn(d))return true;}catch(e){}}" +
                "return false;" +
                "}" +
                "playIn(document);" +
                "})();",
            null,
        )
    }

    fun stop() {
        webView?.stopLoading()
        webView?.loadUrl("about:blank")
    }

    fun setQuality(quality: StreamQuality, fromUser: Boolean = true) {
        if (!fromUser && userPickedQuality) return
        selectedQuality = quality
        if (fromUser) {
            userPickedQuality = true
        }
        val mode = qualityModeFor(quality)
        Log.d(QUALITY_TAG, "setQuality $quality mode=$mode fromUser=$fromUser")
        applyQualityJs(mode, fromUser, scheduleRetries = true)
    }

    private fun qualityModeFor(quality: StreamQuality): String = when (quality) {
        StreamQuality.AUTO -> "auto"
        else -> quality.height.toString()
    }

    private fun applyQualityAfterPageLoad() {
        val mode = if (userPickedQuality) qualityModeFor(selectedQuality) else "360"
        val fromUser = userPickedQuality
        Log.d(QUALITY_TAG, "applyQualityAfterPageLoad mode=$mode fromUser=$fromUser")
        applyQualityJs(mode, fromUser, scheduleRetries = true)
    }

    private fun applyQualityJs(mode: String, fromUser: Boolean, scheduleRetries: Boolean) {
        injectQuality(mode, fromUser)
        if (scheduleRetries) {
            val delays = if (fromUser) {
                listOf(400L, 1000L, 2000L, 4000L, 7000L)
            } else {
                listOf(400L, 1200L, 2500L, 5000L)
            }
            delays.forEach { delayMs ->
                postDelayed({
                    if (!fromUser && userPickedQuality) return@postDelayed
                    injectQuality(mode, fromUser)
                }, delayMs)
            }
        }
    }

    fun setAudioLanguage(language: String) {
        val lang = normalizeAudioLanguage(language)
        val session = currentSession
        val w = webView
        if (session == null || w == null) {
            Log.w(TAG, "setAudioLanguage($lang) ignored — no session/webView")
            return
        }

        Log.d(TAG, "setAudioLanguage request=$lang (loaded=$lastLoadedAudioLanguage)")
        preferredAudioLanguage = lang

        if (shouldUseWebView(session.mpdUrl) && lang != lastLoadedAudioLanguage) {
            cancelPendingRunnables()
            playbackStarted = false
            playbackApisInjected = false
            audioLanguageConfirmed = false
            lastLoadedAudioLanguage = lang
            val headers = buildLoadHeaders(session, lang)
            val ua = resolveUserAgent(session)
            w.settings.userAgentString = ua
            Log.d(TAG, "Reloading gateway for audio=$lang Accept-Language=${headers["Accept-Language"]}")
            w.loadUrl(session.mpdUrl, headers)
            return
        }

        applyAudioLanguageJs(lang, scheduleRetries = true)
    }

    fun release() {
        cancelPendingRunnables()
        pageFinishRunnable?.let { mainHandler.removeCallbacks(it) }
        pageFinishRunnable = null
        val w = webView
        webView = null
        if (w == null) {
            playbackApisInjected = false
            return
        }
        try {
            w.stopLoading()
        } catch (_: Exception) {
        }
        try {
            w.loadUrl("about:blank")
        } catch (_: Exception) {
        }
        try {
            (w.parent as? android.view.ViewGroup)?.removeView(w)
        } catch (_: Exception) {
        }
        try {
            w.removeJavascriptInterface("ShakaPlayerBridge")
        } catch (_: Exception) {
        }
        // Destroy after detaching — destroying an attached WebView can crash the process.
        mainHandler.post {
            try {
                w.destroy()
            } catch (_: Exception) {
            }
        }
        playbackApisInjected = false
    }

    fun getWebView(): WebView? = webView

    fun refreshSession(newSession: StreamSession) {
        currentSession = newSession
        playbackStarted = false
        playbackApisInjected = false
        preferredAudioLanguage = normalizeAudioLanguage(newSession.preferredAudioLanguage)
        lastLoadedAudioLanguage = preferredAudioLanguage
        val wv = webView ?: return
        val headers = buildLoadHeaders(newSession, preferredAudioLanguage)
        val ua = resolveUserAgent(newSession)
        wv.settings.userAgentString = ua
        if (shouldUseWebView(newSession.mpdUrl)) {
            wv.loadUrl(newSession.mpdUrl, headers)
        }
    }

    private fun ensurePlaybackApisInjected() {
        val w = webView ?: return
        if (playbackApisInjected) return
        playbackApisInjected = true
        w.evaluateJavascript(GatewayPlaybackJs.eaMaxOkoaQualityApiScript(), null)
        w.evaluateJavascript(GatewayPlaybackJs.eaMaxAudioLanguageApiScript(), null)
    }

    private fun injectQuality(mode: String, fromUser: Boolean) {
        val w = webView ?: return
        ensurePlaybackApisInjected()
        val safeMode = mode.filter { it.isDigit() || it == 'a' || it == 'u' || it == 't' || it == 'o' }
        w.evaluateJavascript(GatewayPlaybackJs.eaMaxOkoaQualityApiScript(), null)
        w.evaluateJavascript(
            "try{window.__eaMaxPreferredAudioLang='${normalizeAudioLanguage(preferredAudioLanguage)}';" +
                "window.__eaMaxOkoaSetQuality&&window.__eaMaxOkoaSetQuality('$safeMode',${if (fromUser) "true" else "false"});}catch(e){}",
            null,
        )
    }

    private fun applyAudioLanguageJs(language: String, scheduleRetries: Boolean) {
        val w = webView ?: return
        val lang = normalizeAudioLanguage(language)
        if (audioLanguageConfirmed && lang == preferredAudioLanguage) return
        ensurePlaybackApisInjected()
        Log.d(TAG, "applyAudioLanguageJs lang=$lang scheduleRetries=$scheduleRetries")
        w.evaluateJavascript(GatewayPlaybackJs.eaMaxAudioLanguageApiScript(), null)
        w.evaluateJavascript(
            "(function(){" +
                "try{" +
                "window.__eaMaxPreferredAudioLang='$lang';" +
                "if(window.__eaMaxSetAudioLanguage){window.__eaMaxSetAudioLanguage('$lang');}" +
                "}catch(e){}" +
                "})();",
            null,
        )
        if (scheduleRetries) {
            listOf(800L, 2000L, 4000L, 7000L).forEach { delayMs ->
                postDelayed({
                    if (audioLanguageConfirmed) return@postDelayed
                    applyAudioLanguageJs(lang, scheduleRetries = false)
                }, delayMs)
            }
        }
    }

    private fun postDelayed(block: () -> Unit, delayMs: Long) {
        val r = Runnable { block() }
        pendingRunnables.add(r)
        mainHandler.postDelayed(r, delayMs)
    }

    private fun cancelPendingRunnables() {
        pendingRunnables.forEach { mainHandler.removeCallbacks(it) }
        pendingRunnables.clear()
    }

    private fun normalizeAudioLanguage(raw: String): String {
        val v = raw.trim().lowercase()
        return if (v == "en" || v.startsWith("en-") || v == "eng") "en" else "sw"
    }
}

class WebViewJsInterface(
    private val onPlaybackStateChanged: (PlaybackState) -> Unit,
    private val onError: (String) -> Unit,
    private val onAudioProbe: (wanted: String, applied: Boolean) -> Unit = { _, _ -> },
    private val onQualityProbe: (wanted: String, maxH: Int, activeH: Int, applied: Boolean) -> Unit =
        { _, _, _, _ -> },
) {
    @android.webkit.JavascriptInterface
    fun onPlaybackStarted() { onPlaybackStateChanged(PlaybackState.PLAYING) }

    @android.webkit.JavascriptInterface
    fun onPlaybackPaused() { onPlaybackStateChanged(PlaybackState.PAUSED) }

    @android.webkit.JavascriptInterface
    fun onPlaybackTick(seconds: Int) {}

    @android.webkit.JavascriptInterface
    fun onPlaybackError(errorMessage: String) {
        onError("WebView Playback Error: $errorMessage")
    }

    @android.webkit.JavascriptInterface
    fun onPlaybackEnded() { onPlaybackStateChanged(PlaybackState.ENDED) }

    @android.webkit.JavascriptInterface
    fun onAudioLanguageProbe(json: String) {
        Log.d("EaMaxAudio", "probe: $json")
        try {
            val wanted = Regex(""""wanted"\s*:\s*"([^"]+)"""").find(json)?.groupValues?.get(1) ?: ""
            val applied = """"applied"\s*:\s*true""".toRegex().containsMatchIn(json)
            onAudioProbe(wanted, applied)
        } catch (_: Exception) { }
    }

    @android.webkit.JavascriptInterface
    fun onQualityProbe(json: String) {
        Log.d("EaMaxQuality", "probe: $json")
        try {
            fun num(key: String) =
                Regex(""""$key"\s*:\s*(\d+)""").find(json)?.groupValues?.get(1)?.toIntOrNull() ?: 0
            val wanted = Regex(""""wanted"\s*:\s*"([^"]+)"""").find(json)?.groupValues?.get(1) ?: ""
            val applied = """"applied"\s*:\s*true""".toRegex().containsMatchIn(json)
            onQualityProbe(wanted, num("maxH"), num("activeH"), applied)
        } catch (_: Exception) { }
    }
}
