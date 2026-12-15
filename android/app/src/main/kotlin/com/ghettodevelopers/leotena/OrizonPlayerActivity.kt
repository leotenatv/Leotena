package com.ghettodevelopers.leotena

import android.content.pm.ActivityInfo
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.annotation.OptIn
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import com.ghettodevelopers.leotena.domain.model.DrmData
import com.ghettodevelopers.leotena.domain.model.DrmType
import com.ghettodevelopers.leotena.domain.model.PlaybackState
import com.ghettodevelopers.leotena.domain.model.StreamQuality
import com.ghettodevelopers.leotena.domain.model.StreamSession
import com.ghettodevelopers.leotena.player.FallbackStreamParser
import com.ghettodevelopers.leotena.player.GatewayPlaybackResolver
import com.ghettodevelopers.leotena.player.OrizonPlayerFactory
import com.ghettodevelopers.leotena.player.OrizonStreamClient
import com.ghettodevelopers.leotena.player.PlaybackPreferences
import com.ghettodevelopers.leotena.player.StreamSessionBuilder
import com.ghettodevelopers.leotena.player.StreamUrlClassifier
import com.ghettodevelopers.leotena.player.WebViewEngine
import java.util.concurrent.Executors

/**
 * Orizon TV landscape player with format retry + WebView failover for gateway pages.
 */
@OptIn(UnstableApi::class)
class OrizonPlayerActivity : AppCompatActivity() {

    companion object {
        private const val TAG = "OrizonPlayer"
        private const val MAX_SAME_FORMAT_RETRIES = 4
        private const val MAX_PLAYLIST_RESET_RELOADS = 8
        private const val MAX_LIVE_EDGE_JUMPS = 6
        private const val MAX_NETWORK_RETRIES = 8
        private const val MAX_STALE_SEGMENT_RELOADS = 12
        private const val STALE_SEGMENT_RELOAD_MS = 450L
        private const val STARTUP_STALL_MS = 6_000L
        /** How long the chips / controls stay on screen after the last touch. */
        private const val CONTROLS_TIMEOUT_MS = 3_000L
        /** Cycle order shown on the zoom chip. */
        private val ZOOM_MODES = listOf("normal", "fill", "stretched", "contain")
    }

    private var player: ExoPlayer? = null
    private var webViewEngine: WebViewEngine? = null
    private lateinit var playerView: PlayerView
    private lateinit var webContainer: FrameLayout
    private lateinit var chipsContainer: View
    private lateinit var loadingView: View
    private lateinit var zoomChip: LinearLayout
    private lateinit var zoomLabel: TextView
    private lateinit var qualityChip: LinearLayout
    private lateinit var qualityLabel: TextView
    private lateinit var factory: OrizonPlayerFactory
    private lateinit var session: StreamSession
    /** Original embed URL kept for WebView failover after the gateway was resolved for Exo. */
    private var gatewayFallbackUrl: String = ""
    private var playbackPreferences = PlaybackPreferences.current()
    private var zoomMode: String = "contain"
    private var selectedQuality: StreamQuality = StreamQuality.QUALITY_360P
    private val hideChipsRunnable = Runnable { hideChips() }
    private var startupStallReloads = 0
    private val startupStallRunnable = Runnable {
        if (isFinishing || playbackProven || webViewEngine != null) return@Runnable
        val exo = player ?: return@Runnable
        if (exo.playbackState == Player.STATE_READY) return@Runnable
        if (startupStallReloads < 1) {
            startupStallReloads += 1
            Log.w(TAG, "initial Exo startup stalled — auto-reloading in-place")
            startExo(activeFormat, soft = false)
        } else if (gatewayFallbackUrl.isNotBlank()) {
            Log.w(TAG, "initial Exo startup stalled after retry — failing over to WebView")
            startWebView()
        }
    }

    private val formatQueue = ArrayDeque<OrizonPlayerFactory.Format>()
    private val fallbackSessions = ArrayDeque<StreamSession>()
    private var handlingError = false
    private var activeFormat = OrizonPlayerFactory.Format.HLS
    private var playbackProven = false
    private var sameFormatRetries = 0
    private var playlistResetReloads = 0
    private var liveEdgeJumps = 0
    private var networkRetries = 0
    private var staleSegmentReloads = 0
    private val mainHandler = Handler(Looper.getMainLooper())
    private val resolveExecutor = Executors.newSingleThreadExecutor()
    private var audioFallbackApplied = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        WindowCompat.setDecorFitsSystemWindows(window, false)
        applyImmersiveFullscreen()
        enableScreenshotBlocking()
        setContentView(R.layout.activity_orizon_player)

        val extras = intent.extras
        if (extras == null) {
            finish()
            return
        }
        session = try {
            StreamSessionBuilder.fromFlutterBundle(extras)
        } catch (e: Exception) {
            Log.e(TAG, "Invalid playback bundle", e)
            showUnavailableAndFinish()
            return
        }
        if (session.mpdUrl.isEmpty()) {
            showUnavailableAndFinish()
            return
        }

        parseFallbackStreams(extras.getString("fallbackStreamsJson"))
        playbackPreferences = readPlaybackPreferences(extras)
        PlaybackPreferences.update(
            dataSaver = playbackPreferences.dataSaver,
            defaultQuality = playbackPreferences.defaultQuality,
            videoZoomMode = playbackPreferences.videoZoomMode,
        )
        factory = OrizonPlayerFactory(this)
        playerView = findViewById(R.id.player_view)
        webContainer = findViewById(R.id.webview_container)
        chipsContainer = findViewById(R.id.player_chips)
        loadingView = findViewById(R.id.player_loading)
        zoomChip = findViewById(R.id.zoom_chip)
        zoomLabel = findViewById(R.id.zoom_label)
        qualityChip = findViewById(R.id.quality_chip)
        qualityLabel = findViewById(R.id.quality_label)
        selectedQuality = PlaybackPreferences.parseQuality(playbackPreferences.defaultQuality)
        refreshQualityChip()
        qualityChip.setOnClickListener { showQualityDialog() }
        zoomMode = normalizeZoomMode(playbackPreferences.videoZoomMode)
        applyZoomMode(zoomMode, announce = false)
        zoomChip.setOnClickListener { cycleZoom() }
        playerView.setKeepContentOnPlayerReset(true)
        // Always show a spinner while preparing: WHEN_PLAYING stays black if DRM / keys never
        // reach STATE_BUFFERING.
        playerView.setShowBuffering(PlayerView.SHOW_BUFFERING_ALWAYS)
        playerView.keepScreenOn = true
        // Controls (Media3 bar + quality / zoom chips) stay hidden until the user touches the
        // screen, then fade out again after CONTROLS_TIMEOUT_MS.
        playerView.controllerAutoShow = false
        playerView.controllerShowTimeoutMs = CONTROLS_TIMEOUT_MS.toInt()
        playerView.controllerHideOnTouch = true
        playerView.hideController()
        playerView.setControllerVisibilityListener(
            PlayerView.ControllerVisibilityListener { visibility ->
                if (visibility == View.VISIBLE) showChips() else hideChips()
            },
        )
        playerView.setShowPreviousButton(false)
        playerView.setShowNextButton(false)
        playerView.setShowFastForwardButton(false)
        playerView.setShowRewindButton(false)
        playerView.setShowSubtitleButton(false)
        playerView.setErrorMessageProvider { error: PlaybackException ->
            if (factory.isHlsPlaylistReset(error) || isBehindLiveWindow(error) || isStaleSegment(error)) {
                android.util.Pair(0, "")
            } else {
                android.util.Pair(0, getString(R.string.channel_unavailable_message))
            }
        }
        // Device back always leaves the player (do not navigate WebView history).
        onBackPressedDispatcher.addCallback(
            this,
            object : OnBackPressedCallback(true) {
                override fun handleOnBackPressed() {
                    leavePlayer()
                }
            },
        )

        // Draw the player screen (black + spinner) now; build ExoPlayer / DRM and start loading
        // on the next loop turn so the window appears instantly.
        mainHandler.post { startInitialPlayback() }
    }

    private fun showLoading() {
        if (::loadingView.isInitialized) loadingView.visibility = View.VISIBLE
    }

    private fun hideLoading() {
        if (::loadingView.isInitialized) loadingView.visibility = View.GONE
    }

    /**
     * Picks the right route for whatever link we were given:
     * - embed / gateway page → resolve to a real manifest, then ExoPlayer (WebView as failover)
     * - no file extension (IPTV panel, tokenised CDN, `?id=` endpoint) → sniff the format first
     * - HLS / DASH / MPEG-TS / MP4 … → ExoPlayer directly
     */
    private fun startInitialPlayback() {
        if (isFinishing) return
        showLoading()
        val url = session.mpdUrl
        OrizonStreamClient.preconnect(url)
        val classified = factory.lockedFormat(url) ?: factory.classify(url)
        Log.i(TAG, "open classified=$classified url=${safeUrlForLogs(url)}")
        if (classified == OrizonPlayerFactory.Format.GATEWAY || StreamUrlClassifier.needsWebPlayer(url)) {
            resolveGatewayThenPlay()
        } else if (factory.needsProbe(url)) {
            // Pre-build ExoPlayer while the network format probe runs in parallel.
            try {
                ensurePlayer()
            } catch (e: Exception) {
                Log.w(TAG, "pre-create player failed: ${e.message}")
            }
            factory.detectFormatAsync(session) { sniffed ->
                if (isFinishing) return@detectFormatAsync
                Log.i(TAG, "sniffed format=$sniffed url=${safeUrlForLogs(session.mpdUrl)}")
                val format = if (sniffed == OrizonPlayerFactory.Format.GATEWAY) {
                    OrizonPlayerFactory.Format.HLS
                } else {
                    sniffed
                }
                enqueueFormats(format)
                startExo(format)
            }
        } else {
            enqueueFormats(classified)
            startExo(classified)
        }
    }

    /** Embed / gateway page: resolve player.php JSON / HTML → ExoPlayer. WebView is the failover. */
    private fun resolveGatewayThenPlay() {
        gatewayFallbackUrl = session.mpdUrl
        Log.i(TAG, "gateway resolve… url=${safeUrlForLogs(session.mpdUrl)}")
        // Build the player while the network resolve runs so Exo is ready the moment the
        // stream URL arrives.
        mainHandler.post {
            if (!isFinishing && player == null && webViewEngine == null) {
                try {
                    ensurePlayer()
                } catch (e: Exception) {
                    Log.w(TAG, "pre-create player failed: ${e.message}")
                }
            }
        }
        val snapshot = session
        resolveExecutor.execute {
            val resolved = try {
                GatewayPlaybackResolver.resolve(snapshot)
            } catch (e: Exception) {
                Log.w(TAG, "gateway resolve failed: ${e.message}")
                null
            }
            mainHandler.post {
                if (isFinishing) return@post
                if (resolved != null && resolved.streamUrl.isNotBlank()) {
                    session = GatewayPlaybackResolver.toStreamSession(snapshot, resolved)
                    OrizonStreamClient.preconnect(session.mpdUrl)
                    val format = factory.lockedFormat(session.mpdUrl) ?: factory.classify(session.mpdUrl)
                    val playFormat = if (format == OrizonPlayerFactory.Format.GATEWAY) {
                        if (resolved.isHls) OrizonPlayerFactory.Format.HLS else OrizonPlayerFactory.Format.DASH
                    } else {
                        format
                    }
                    Log.i(TAG, "gateway resolved drm=${session.drmType} → Exo format=$playFormat")
                    enqueueFormats(playFormat)
                    startExo(playFormat)
                } else {
                    Log.w(TAG, "gateway resolve empty → WebView fallback")
                    startWebView()
                }
            }
        }
    }

    private fun readPlaybackPreferences(extras: Bundle): PlaybackPreferences {
        val dataSaver = extras.getBoolean("dataSaver")
        val defaultQuality = extras.getString("defaultQuality")?.trim().orEmpty().ifEmpty { "360p" }
        val zoom = extras.getString("videoZoomMode")?.lowercase()?.trim().orEmpty().ifEmpty { "contain" }
        return PlaybackPreferences(
            dataSaver = dataSaver,
            defaultQuality = defaultQuality,
            videoZoomMode = zoom,
        )
    }

    private fun refreshQualityChip() {
        if (!::qualityLabel.isInitialized) return
        qualityLabel.text = getString(R.string.player_chip_quality, selectedQuality.label)
    }

    private fun showQualityDialog() {
        if (isFinishing) return
        val qualities = listOf(
            StreamQuality.AUTO,
            StreamQuality.QUALITY_240P,
            StreamQuality.QUALITY_360P,
            StreamQuality.QUALITY_480P,
            StreamQuality.QUALITY_720P,
            StreamQuality.QUALITY_1080P,
        )
        val initial = qualities.indexOf(selectedQuality).let { if (it >= 0) it else 0 }
        try {
            AlertDialog.Builder(this, androidx.appcompat.R.style.Theme_AppCompat_Dialog_Alert)
                .setTitle(R.string.pick_quality)
                .setSingleChoiceItems(
                    qualities.map { it.label }.toTypedArray(),
                    initial,
                ) { d, which ->
                    val q = qualities.getOrNull(which) ?: return@setSingleChoiceItems
                    applyQuality(q)
                    d.dismiss()
                }
                .setNegativeButton(android.R.string.cancel, null)
                .show()
        } catch (e: Exception) {
            Log.e(TAG, "showQualityDialog", e)
        }
    }

    private fun applyQuality(quality: StreamQuality) {
        selectedQuality = quality
        playbackPreferences = PlaybackPreferences.fromQuality(
            quality,
            dataSaver = playbackPreferences.dataSaver,
        ).copy(videoZoomMode = zoomMode)
        PlaybackPreferences.update(
            dataSaver = playbackPreferences.dataSaver,
            defaultQuality = playbackPreferences.defaultQuality,
            videoZoomMode = zoomMode,
        )
        refreshQualityChip()
        val exo = player
        if (exo != null) {
            val selector = exo.trackSelector as? DefaultTrackSelector
            if (selector != null) {
                selector.parameters = selector.buildUponParameters()
                    .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                    .setMaxVideoSize(Int.MAX_VALUE, playbackPreferences.maxVideoHeight())
                    .setForceHighestSupportedBitrate(false)
                    .build()
            }
            exo.playWhenReady = true
        }
        webViewEngine?.setQuality(quality, fromUser = true)
        Log.i(TAG, "quality → ${quality.label}")
    }

    private fun normalizeZoomMode(raw: String): String {
        return when (raw.lowercase().trim()) {
            "fill", "cover", "zoom" -> "fill"
            "stretched", "stretch" -> "stretched"
            "normal", "fit" -> "normal"
            "contain" -> "contain"
            else -> "contain"
        }
    }

    private fun cycleZoom() {
        val idx = ZOOM_MODES.indexOf(zoomMode).let { if (it < 0) 0 else it }
        val next = ZOOM_MODES[(idx + 1) % ZOOM_MODES.size]
        applyZoomMode(next, announce = true)
    }

    private fun applyZoomMode(mode: String, announce: Boolean) {
        zoomMode = normalizeZoomMode(mode)
        playbackPreferences = playbackPreferences.copy(videoZoomMode = zoomMode)
        PlaybackPreferences.update(
            dataSaver = playbackPreferences.dataSaver,
            defaultQuality = playbackPreferences.defaultQuality,
            videoZoomMode = zoomMode,
        )
        // Distinct Exo modes: normal≈height-fit, contain=letterbox, fill=crop, stretch=distort.
        playerView.resizeMode = when (zoomMode) {
            "fill" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            "stretched" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            "normal" -> AspectRatioFrameLayout.RESIZE_MODE_FIXED_HEIGHT
            else -> AspectRatioFrameLayout.RESIZE_MODE_FIT // contain
        }
        webViewEngine?.setZoomMode(zoomMode)
        zoomLabel.setText(
            when (zoomMode) {
                "fill" -> R.string.zoom_fill
                "stretched" -> R.string.zoom_stretched
                "normal" -> R.string.zoom_normal
                else -> R.string.zoom_contain
            },
        )
        if (announce) {
            Toast.makeText(this, zoomLabel.text, Toast.LENGTH_SHORT).show()
        }
    }

    private fun enqueueFormats(first: OrizonPlayerFactory.Format) {
        formatQueue.clear()
        sameFormatRetries = 0
        playbackProven = false
        // A known playlist or file stays on that parser. Trying DASH on `#EXTM3U` stops the stream.
        if (factory.lockedFormat(session.mpdUrl) != null) return
        val rest = listOf(
            OrizonPlayerFactory.Format.HLS,
            OrizonPlayerFactory.Format.DASH,
            OrizonPlayerFactory.Format.PROGRESSIVE,
        ).filter { it != first }
        formatQueue.addAll(rest)
    }

    /** Builds ExoPlayer once (renderers, track selector, load control) and attaches the view. */
    private fun ensurePlayer(): ExoPlayer {
        player?.let { return it }
        val created = factory.createPlayer(
            session.preferredAudioLanguage,
            playbackPreferences,
        )
        created.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                // Media3 draws its own buffering spinner from here on: avoid two circles.
                if (playbackState == Player.STATE_BUFFERING || playbackState == Player.STATE_READY) {
                    hideLoading()
                }
                if (playbackState == Player.STATE_READY) {
                    mainHandler.removeCallbacks(startupStallRunnable)
                    playbackProven = true
                    sameFormatRetries = 0
                    playlistResetReloads = 0
                    liveEdgeJumps = 0
                    networkRetries = 0
                    staleSegmentReloads = 0
                    startupStallReloads = 0
                    formatQueue.clear()
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                ensureAudioTrack(created, tracks)
            }

            override fun onPlayerError(error: PlaybackException) {
                handlePlaybackError(error)
            }
        })
        player = created
        playerView.player = created
        return created
    }

    private fun startExo(format: OrizonPlayerFactory.Format, soft: Boolean = false) {
        handlingError = false
        activeFormat = format
        try {
            val exo = ensurePlayer()
            playerView.visibility = View.VISIBLE
            webContainer.visibility = View.GONE
            if (!soft && exo.mediaItemCount > 0) {
                exo.stop()
                exo.clearMediaItems()
            }
            factory.play(exo, session, format)
            mainHandler.removeCallbacks(startupStallRunnable)
            if (!playbackProven) {
                mainHandler.postDelayed(startupStallRunnable, STARTUP_STALL_MS)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start Exo format=$format", e)
            retryOrFail()
        }
    }

    private fun startWebView() {
        handlingError = false
        // Prefer the original embed URL for the in-page player; the resolved manifest is for Exo only.
        val webSession = if (gatewayFallbackUrl.isNotBlank() && session.mpdUrl != gatewayFallbackUrl) {
            session.copy(
                mpdUrl = gatewayFallbackUrl,
                licenseUrl = "",
                drmType = DrmType.NONE,
                drmData = DrmData(headers = null),
            )
        } else {
            session
        }
        Log.i(TAG, "failover → WebView url=${safeUrlForLogs(webSession.mpdUrl)}")
        mainHandler.removeCallbacks(startupStallRunnable)
        showLoading()
        try {
            playerView.player = null
            player?.release()
            player = null
            playerView.visibility = View.GONE
            webContainer.visibility = View.VISIBLE
            webViewEngine?.release()
            val engine = WebViewEngine(
                context = this,
                onPlaybackStateChanged = { state ->
                    when (state) {
                        PlaybackState.PLAYING, PlaybackState.PAUSED -> hideLoading()
                        PlaybackState.BUFFERING -> if (webViewEngine?.isPlaying() != true) showLoading()
                        PlaybackState.ENDED -> showUnavailableAndFinish()
                        else -> Unit
                    }
                },
                onError = { err ->
                    Log.e(TAG, "WebView error $err")
                    showUnavailableAndFinish()
                },
            )
            engine.initialize(webSession)
            val web = engine.getWebView()
            if (web != null) {
                (web.parent as? ViewGroup)?.removeView(web)
                webContainer.removeAllViews()
                webContainer.addView(
                    web,
                    FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT,
                    ),
                )
            }
            webViewEngine = engine
            engine.setZoomMode(zoomMode)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start WebView", e)
            showUnavailableAndFinish()
        }
    }

    private fun handlePlaybackError(error: PlaybackException) {
        if (isFinishing || handlingError) return
        if (isBehindLiveWindow(error)) {
            recoverLiveEdge()
            return
        }
        if (isStaleSegment(error)) {
            recoverStaleSegment()
            return
        }
        if (factory.isHlsPlaylistReset(error)) {
            if (playlistResetReloads < MAX_PLAYLIST_RESET_RELOADS) {
                playlistResetReloads += 1
                handlingError = true
                Log.w(TAG, "Live HLS playlist restarted — reloading ($playlistResetReloads)")
                startExo(activeFormat, soft = true)
                return
            }
        }
        if (isNetworkFailure(error) && networkRetries < MAX_NETWORK_RETRIES) {
            networkRetries += 1
            val delayMs = (600L * networkRetries).coerceAtMost(6_000L)
            handlingError = true
            Log.w(TAG, "No network — retry $networkRetries in ${delayMs}ms (${error.cause?.message})")
            mainHandler.postDelayed({
                if (isFinishing) return@postDelayed
                startExo(activeFormat, soft = true)
            }, delayMs)
            return
        }
        handlingError = true
        Log.e(
            TAG,
            "Playback error ${error.errorCode} url=${safeUrlForLogs(session.mpdUrl)} cause=${error.cause?.message}",
            error,
        )
        retryOrFail(isHttpAccessError(error))
    }

    private fun isBehindLiveWindow(error: PlaybackException): Boolean {
        if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) return true
        return generateSequence(error.cause) { it.cause }
            .any { it.javaClass.simpleName == "BehindLiveWindowException" }
    }

    /**
     * Swahili is preferred, but a beIN-style stream often has only Arabic or English.
     * Leaving the preference set can leave the audio renderer with nothing to play.
     */
    private fun ensureAudioTrack(exo: ExoPlayer, tracks: Tracks) {
        if (audioFallbackApplied) return
        val audioGroups = tracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO }
        if (audioGroups.isEmpty()) return
        if (audioGroups.any { it.isSelected }) return
        audioFallbackApplied = true
        Log.w(TAG, "preferred audio missing — using the stream default track")
        exo.trackSelectionParameters = exo.trackSelectionParameters
            .buildUpon()
            .setPreferredAudioLanguage(null)
            .build()
    }

    /** The live playlist moved on. Jump to the current edge instead of changing parser. */
    private fun recoverLiveEdge() {
        val exo = player
        if (exo != null && liveEdgeJumps < MAX_LIVE_EDGE_JUMPS) {
            liveEdgeJumps += 1
            handlingError = true
            Log.w(TAG, "behind live window — seeking to live edge ($liveEdgeJumps)")
            mainHandler.post {
                if (isFinishing) return@post
                val current = player ?: return@post
                handlingError = false
                current.seekToDefaultPosition()
                current.prepare()
                current.playWhenReady = true
            }
            return
        }
        if (sameFormatRetries < MAX_SAME_FORMAT_RETRIES) {
            sameFormatRetries += 1
            liveEdgeJumps = 0
            Log.w(TAG, "behind live window — reloading $activeFormat attempt=$sameFormatRetries")
            formatQueue.clear()
            startExo(activeFormat)
            return
        }
        handlingError = true
        showUnavailableAndFinish()
    }

    private fun isNetworkFailure(error: PlaybackException): Boolean {
        if (error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED ||
            error.errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT
        ) {
            return true
        }
        return generateSequence(error.cause) { it.cause }.any { cause ->
            cause is java.net.UnknownHostException ||
                cause is java.net.ConnectException ||
                cause is java.net.NoRouteToHostException ||
                cause is java.net.SocketException
        }
    }

    /** Live CDNs rotate hosts. A 404 is an expired segment, not a denied channel. */
    private fun isStaleSegment(error: PlaybackException): Boolean {
        val message = generateSequence(error.cause) { it.cause }
            .mapNotNull { it.message?.lowercase() }
            .joinToString(" ")
        if (!message.contains("response code: 404") && !message.contains("response code: 410")) {
            return false
        }
        return error.errorCode == PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS ||
            message.contains("response code:")
    }

    private fun recoverStaleSegment() {
        if (staleSegmentReloads >= MAX_STALE_SEGMENT_RELOADS) {
            handlingError = true
            Log.w(TAG, "segment 404 persisted — giving up")
            retryOrFail(false)
            return
        }
        staleSegmentReloads += 1
        handlingError = true
        Log.w(TAG, "segment 404 — refreshing playlist ($staleSegmentReloads)")
        mainHandler.postDelayed({
            if (isFinishing) return@postDelayed
            startExo(activeFormat)
        }, STALE_SEGMENT_RELOAD_MS)
    }

    private fun isHttpAccessError(error: PlaybackException): Boolean {
        val message = generateSequence(error.cause) { it.cause }
            .mapNotNull { it.message?.lowercase() }
            .joinToString(" ")
        return message.contains("response code: 403") ||
            message.contains("response code: 401")
    }

    private fun retryOrFail(httpAccessError: Boolean = false) {
        val locked = factory.lockedFormat(session.mpdUrl)
        if (httpAccessError && gatewayFallbackUrl.isNotBlank()) {
            GatewayPlaybackResolver.invalidate(gatewayFallbackUrl)
            if (playbackProven && sameFormatRetries < 2) {
                sameFormatRetries += 1
                Log.w(TAG, "HTTP access error after playback — refreshing gateway token ($sameFormatRetries)")
                session = session.copy(
                    mpdUrl = gatewayFallbackUrl,
                    licenseUrl = "",
                    drmType = DrmType.NONE,
                    drmData = DrmData(headers = null),
                )
                resolveGatewayThenPlay()
                return
            }
            if (!playbackProven) {
                Log.w(TAG, "HTTP access error on initial resolved gateway — immediate WebView failover")
                formatQueue.clear()
                val nextFallback = fallbackSessions.removeFirstOrNull()
                if (nextFallback != null) {
                    session = nextFallback
                    gatewayFallbackUrl = ""
                    player?.let {
                        it.stop()
                        it.clearMediaItems()
                    }
                    startInitialPlayback()
                    return
                }
                if (webViewEngine == null) {
                    startWebView()
                    return
                }
            }
        }
        if (locked != null || playbackProven) {
            val format = locked ?: activeFormat
            val maxRetries = if (httpAccessError && !playbackProven) 1 else MAX_SAME_FORMAT_RETRIES
            if (sameFormatRetries < maxRetries) {
                sameFormatRetries += 1
                Log.w(TAG, "reload format=$format attempt=$sameFormatRetries")
                startExo(format)
                return
            }
            Log.w(TAG, "format=$format exhausted — not switching parser")
        } else {
            if (httpAccessError) {
                formatQueue.clear()
                Log.w(TAG, "HTTP access error — skip format retries")
            }
            val nextFormat = formatQueue.removeFirstOrNull()
            if (nextFormat != null) {
                Log.w(TAG, "retry format=$nextFormat")
                startExo(nextFormat)
                return
            }
        }
        val next = fallbackSessions.removeFirstOrNull()
        if (next != null) {
            Log.w(TAG, "retry fallback url=${safeUrlForLogs(next.mpdUrl)}")
            session = next
            gatewayFallbackUrl = ""
            player?.let {
                it.stop()
                it.clearMediaItems()
            }
            startInitialPlayback()
            return
        }
        // WebView failover: after a failed Exo on a resolved gateway, or for links whose format
        // could not be established.
        if (webViewEngine == null &&
            (gatewayFallbackUrl.isNotBlank() || (locked == null && !playbackProven))
        ) {
            startWebView()
            return
        }
        showUnavailableAndFinish()
    }

    private fun parseFallbackStreams(json: String?) {
        if (json.isNullOrBlank()) return
        try {
            FallbackStreamParser.parse(json, session)
                .filter { it.mpdUrl != session.mpdUrl }
                .forEach { fallbackSessions.add(it) }
        } catch (e: Exception) {
            Log.w(TAG, "fallbackStreamsJson parse failed", e)
        }
    }

    /** Any touch or key press reveals the chips (works for Exo and WebView); they auto-hide again. */
    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (ev.actionMasked == MotionEvent.ACTION_DOWN) showChips()
        return super.dispatchTouchEvent(ev)
    }

    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        if (event.action == android.view.KeyEvent.ACTION_DOWN) showChips()
        return super.dispatchKeyEvent(event)
    }

    private fun showChips() {
        if (!::chipsContainer.isInitialized) return
        mainHandler.removeCallbacks(hideChipsRunnable)
        chipsContainer.animate().cancel()
        if (chipsContainer.visibility != View.VISIBLE) {
            chipsContainer.alpha = 0f
            chipsContainer.visibility = View.VISIBLE
        }
        chipsContainer.animate().alpha(1f).setDuration(150L).start()
        mainHandler.postDelayed(hideChipsRunnable, CONTROLS_TIMEOUT_MS)
    }

    private fun hideChips() {
        if (!::chipsContainer.isInitialized) return
        mainHandler.removeCallbacks(hideChipsRunnable)
        chipsContainer.animate().cancel()
        chipsContainer.animate().alpha(0f).setDuration(200L).withEndAction {
            chipsContainer.visibility = View.GONE
        }.start()
    }

    override fun onPause() {
        super.onPause()
        player?.pause()
        webViewEngine?.pause()
    }

    override fun onResume() {
        super.onResume()
        applyImmersiveFullscreen()
        player?.play()
        webViewEngine?.play()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) applyImmersiveFullscreen()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
        resolveExecutor.shutdownNow()
        try {
            playerView.player = null
        } catch (_: Exception) {
        }
        try {
            player?.release()
        } catch (_: Exception) {
        }
        player = null
        try {
            webViewEngine?.release()
        } catch (_: Exception) {
        }
        webViewEngine = null
        super.onDestroy()
    }

    private fun leavePlayer() {
        if (isFinishing) return
        try {
            setResult(RESULT_OK)
        } catch (_: Exception) {
        }
        try {
            playerView.player = null
            player?.stop()
            player?.release()
        } catch (_: Exception) {
        }
        player = null
        try {
            webViewEngine?.release()
        } catch (_: Exception) {
        }
        webViewEngine = null
        finish()
    }

    private fun applyImmersiveFullscreen() {
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.hide(WindowInsetsCompat.Type.systemBars())
        controller.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        window.decorView.systemUiVisibility = (
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_FULLSCREEN
                or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            )
    }

    private fun showUnavailableAndFinish() {
        if (isFinishing) return
        hideLoading()
        try {
            val msg = getString(R.string.channel_unavailable_message)
                .ifBlank { "Channel haipatikani sasa." }
            AlertDialog.Builder(this)
                .setMessage(msg)
                .setPositiveButton(R.string.ok_understood) { _, _ -> leavePlayer() }
                .setOnCancelListener { leavePlayer() }
                .setCancelable(true)
                .show()
        } catch (_: Exception) {
            leavePlayer()
        }
    }
}
