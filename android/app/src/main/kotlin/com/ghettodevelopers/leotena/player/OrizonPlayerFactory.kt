package com.ghettodevelopers.leotena.player

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.dash.DashMediaSource
import androidx.media3.exoplayer.drm.DefaultDrmSessionManager
import androidx.media3.exoplayer.drm.ExoMediaDrm
import androidx.media3.exoplayer.drm.FrameworkMediaDrm
import androidx.media3.exoplayer.drm.HttpMediaDrmCallback
import androidx.media3.exoplayer.drm.LocalMediaDrmCallback
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.trackselection.AdaptiveTrackSelection
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.upstream.DefaultBandwidthMeter
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer
import androidx.media3.exoplayer.video.VideoRendererEventListener
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.ts.DefaultTsPayloadReaderFactory
import androidx.media3.extractor.ts.TsExtractor
import com.ghettodevelopers.leotena.domain.model.DrmData
import com.ghettodevelopers.leotena.domain.model.DrmType
import com.ghettodevelopers.leotena.domain.model.StreamSession
import com.ghettodevelopers.leotena.safeUrlForLogs
import org.json.JSONArray
import org.json.JSONObject
import java.util.ArrayList

/**
 * Orizon TV 1.7.1 player factory (`mi1` / DirectPlay).
 * Builds ExoPlayer + DASH/HLS/progressive sources over OkHttp, with Widevine/ClearKey.
 * Same player stack as EaMax: any link type (HLS, DASH, MPEG-TS, MP4, IPTV panel links,
 * tokenised CDNs) is classified, content-sniffed when it has no extension, and played.
 */
@OptIn(UnstableApi::class)
class OrizonPlayerFactory(private val context: Context) {

    fun createPlayer(
        preferredAudioLanguage: String = "sw",
        preferences: PlaybackPreferences = PlaybackPreferences.current(),
    ): ExoPlayer {
        // Live TV: keep a deep cushion so DRM/network hiccups never flash BUFFERING
        // (feels like play→pause→play). Start fast, refill at network speed.
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                MIN_BUFFER_MS,
                MAX_BUFFER_MS,
                BUFFER_FOR_PLAYBACK_MS,
                BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_MS,
            )
            .setPrioritizeTimeOverSizeThresholds(true)
            .setBackBuffer(BACK_BUFFER_MS, false)
            .build()

        val maxVideoHeight = preferences.maxVideoHeight().let { height ->
            if (height == Int.MAX_VALUE) 1080 else height
        }
        // Slow ABR upswitches — rapid quality flips look like scratches on live DASH.
        val abrFactory = AdaptiveTrackSelection.Factory(
            /* minDurationForQualityIncreaseMs= */ 15_000,
            /* maxDurationForQualityDecreaseMs= */ 8_000,
            /* minDurationToRetainAfterDiscardMs= */ 12_000,
            /* bandwidthFraction= */ 0.7f,
        )
        val trackSelector = DefaultTrackSelector(context, abrFactory)
        trackSelector.parameters = trackSelector.buildUponParameters()
            .setPreferredAudioLanguages(
                *preferredAudioLanguageAliases(preferredAudioLanguage).toTypedArray(),
            )
            .setMaxVideoSize(Int.MAX_VALUE, maxVideoHeight)
            .setForceHighestSupportedBitrate(false)
            .setAllowVideoMixedMimeTypeAdaptiveness(true)
            .setAllowVideoNonSeamlessAdaptiveness(false)
            .setAllowAudioMixedMimeTypeAdaptiveness(true)
            .setAllowAudioMixedSampleRateAdaptiveness(false)
            .setAllowAudioMixedChannelCountAdaptiveness(false)
            .setTunnelingEnabled(false)
            .build()

        val renderersFactory = object : DefaultRenderersFactory(context) {
            override fun buildAudioSink(
                context: Context,
                enableFloatOutput: Boolean,
                enableAudioTrackPlaybackParams: Boolean,
            ): AudioSink {
                val base = DefaultAudioSink.Builder(context)
                    .setEnableFloatOutput(enableFloatOutput)
                    // AudioTrack playback params resample even at 1x and scratch the sound.
                    .setEnableAudioTrackPlaybackParams(false)
                    .setAudioTrackBufferSizeProvider(SteadyAudioBuffer)
                    .build()
                return DiscontinuityTolerantAudioSink(base)
            }

            override fun buildVideoRenderers(
                context: Context,
                extensionRendererMode: Int,
                mediaCodecSelector: MediaCodecSelector,
                enableDecoderFallback: Boolean,
                eventHandler: Handler,
                eventListener: VideoRendererEventListener,
                allowedVideoJoiningTimeMs: Long,
                out: ArrayList<Renderer>,
            ) {
                out.add(
                    object : MediaCodecVideoRenderer(
                        context,
                        mediaCodecSelector,
                        allowedVideoJoiningTimeMs,
                        enableDecoderFallback,
                        eventHandler,
                        eventListener,
                        MAX_DROPPED_VIDEO_FRAMES_TO_NOTIFY,
                    ) {
                        override fun shouldDropBuffersToKeyframe(
                            earlyUs: Long,
                            elapsedRealtimeUs: Long,
                            isLastBuffer: Boolean,
                        ): Boolean = false

                        override fun shouldDropOutputBuffer(
                            earlyUs: Long,
                            elapsedRealtimeUs: Long,
                            isLastBuffer: Boolean,
                        ): Boolean {
                            // A negative earlyUs means the frame is late. HTTP MPEG-TS
                            // clocks jump; dropping those frames is the visible scratch.
                            if (earlyUs > -LATE_FRAME_GRACE_US) return false
                            return super.shouldDropOutputBuffer(earlyUs, elapsedRealtimeUs, isLastBuffer)
                        }

                        override fun shouldForceRenderOutputBuffer(
                            earlyUs: Long,
                            elapsedSinceLastRenderUs: Long,
                        ): Boolean {
                            return earlyUs < 0 && elapsedSinceLastRenderUs > 30_000L
                        }
                    },
                )
            }
        }.apply {
            setEnableDecoderFallback(true)
            setEnableAudioTrackPlaybackParams(false)
            setAllowedVideoJoiningTimeMs(VIDEO_JOIN_MS)
            setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)
        }

        // Seed ABR near the default ladder (360p) so startup does not jump to 720p+ first.
        val bandwidthMeter = DefaultBandwidthMeter.Builder(context)
            .setInitialBitrateEstimate(initialBitrateForHeight(maxVideoHeight))
            .build()

        return ExoPlayer.Builder(context)
            .setRenderersFactory(renderersFactory)
            .setTrackSelector(trackSelector)
            .setLoadControl(loadControl)
            .setBandwidthMeter(bandwidthMeter)
            .setWakeMode(C.WAKE_MODE_LOCAL)
            .setHandleAudioBecomingNoisy(true)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                    .build(),
                /* handleAudioFocus = */ true,
            )
            .setSeekBackIncrementMs(10_000)
            .setSeekForwardIncrementMs(10_000)
            .build()
            .apply {
                videoScalingMode = C.VIDEO_SCALING_MODE_SCALE_TO_FIT
                videoChangeFrameRateStrategy = C.VIDEO_CHANGE_FRAME_RATE_STRATEGY_OFF
                setForegroundMode(true)
                repeatMode = Player.REPEAT_MODE_OFF
                volume = 1f
                playWhenReady = true
            }
    }

    fun play(player: ExoPlayer, session: StreamSession, formatOverride: Format? = null) {
        val url = session.mpdUrl.trim()
        require(url.isNotEmpty()) { "URL cannot be empty" }
        val format = formatOverride ?: classify(url)
        if (format == Format.GATEWAY) {
            throw IllegalArgumentException("Gateway URL must use WebView")
        }
        // Keys on the session always win — stale WIDEVINE + ClearKey material → Exo 6001/6004.
        val playSession = if (
            !session.drmData.keys.isNullOrEmpty() &&
            session.drmType != DrmType.CLEARKEY
        ) {
            Log.i(TAG, "play: force CLEARKEY over ${session.drmType}")
            session.copy(
                drmType = DrmType.CLEARKEY,
                licenseUrl = "",
                drmData = DrmData(keys = session.drmData.keys, headers = null),
            )
        } else {
            session
        }
        Log.i(
            TAG,
            "play format=$format drm=${playSession.drmType} " +
                "keys=${playSession.drmData.keys?.size ?: 0} url=${safeUrlForLogs(url)}",
        )
        if (format == Format.HLS) {
            HlsPlaylistStitcher.reset()
        }
        val headers = buildHeaders(playSession)
        val dataSource = OrizonStreamClient.dataSourceFactory(headers)
        val mediaItem = buildMediaItem(playSession, format, headers)
        val factory = mediaSourceFactory(format, dataSource)
        if (playSession.drmType != DrmType.NONE) {
            try {
                val drm = createDrmSessionManager(playSession, headers)
                factory.setDrmSessionManagerProvider { drm }
            } catch (e: Exception) {
                if (format != Format.HLS) throw e
                Log.w(TAG, "DRM manager skipped for HLS: ${e.message}")
            }
        }
        player.setMediaSource(factory.createMediaSource(mediaItem))
        player.prepare()
        player.playWhenReady = true
    }

    fun classify(url: String): Format {
        val trimmed = url.trim()
        when (StreamUrlClassifier.strongFormat(trimmed)) {
            StreamUrlClassifier.Format.DASH -> return Format.DASH
            StreamUrlClassifier.Format.HLS -> return Format.HLS
            StreamUrlClassifier.Format.PROGRESSIVE -> return Format.PROGRESSIVE
            else -> Unit
        }
        return when (StreamUrlClassifier.detectFormat(trimmed)) {
            StreamUrlClassifier.Format.DASH -> Format.DASH
            StreamUrlClassifier.Format.HLS -> {
                // IPTV-style URLs without .m3u8 often serve raw TS — HLS parser fails with EXTM3U.
                if (StreamUrlClassifier.isLikelyIptvLiveUrl(trimmed) &&
                    !trimmed.contains(".m3u8", ignoreCase = true) &&
                    !trimmed.contains(".m3u", ignoreCase = true)
                ) {
                    Format.PROGRESSIVE
                } else {
                    Format.HLS
                }
            }
            StreamUrlClassifier.Format.PROGRESSIVE -> Format.PROGRESSIVE
            StreamUrlClassifier.Format.GATEWAY -> Format.GATEWAY
            StreamUrlClassifier.Format.UNKNOWN -> Format.PROGRESSIVE
        }
    }

    enum class Format { DASH, HLS, PROGRESSIVE, GATEWAY }

    /** Live bridges often publish a new media sequence. That is a restart, not a broken stream. */
    fun isHlsPlaylistReset(error: Throwable): Boolean {
        return generateSequence(error) { it.cause }
            .any { it.javaClass.simpleName == "PlaylistResetException" }
    }

    /**
     * Extension is the format. A `.m3u8` body is `#EXTM3U`, so a later DASH or
     * progressive attempt parses it as XML or a media file and stops playback.
     */
    fun lockedFormat(url: String): Format? {
        // Real file extension on the path (tolerates ;params, trailing /, UPPER-case, %-encoding).
        if (StreamUrlClassifier.pathExtension(url).isEmpty()) return null
        return when (StreamUrlClassifier.pathFormat(url)) {
            StreamUrlClassifier.Format.HLS -> Format.HLS
            StreamUrlClassifier.Format.DASH -> Format.DASH
            StreamUrlClassifier.Format.PROGRESSIVE -> Format.PROGRESSIVE
            else -> null
        }
    }

    /**
     * True when the format is only a guess (no file extension): IPTV panels, tokenised CDN
     * paths, `?format=` hints, unknown links. Those are content-sniffed before Exo starts so
     * the first attempt is the right one (faster start, no wrong-parser flash).
     */
    fun needsProbe(url: String): Boolean =
        lockedFormat(url) == null &&
            !StreamUrlClassifier.needsWebPlayer(url) &&
            url.trim().startsWith("http", ignoreCase = true)

    /** Headers Exo will use for this session — also used by the format probe. */
    fun requestHeaders(session: StreamSession): Map<String, String> = buildHeaders(session)

    /**
     * Sniffs the real format off the main thread (<=4s), then calls [onResult] on the main
     * thread. Falls back to [classify] when the host does not answer.
     */
    fun detectFormatAsync(session: StreamSession, onResult: (Format) -> Unit) {
        val url = session.mpdUrl.trim()
        val headers = runCatching { buildHeaders(session) }.getOrDefault(emptyMap())
        val main = Handler(Looper.getMainLooper())
        MediaFormatProbe.executor.execute {
            val sniffed = try {
                MediaFormatProbe.probe(url, headers)
            } catch (_: Exception) {
                null
            }
            main.post { onResult(sniffed ?: classify(url)) }
        }
    }

    private fun mediaSourceFactory(
        format: Format,
        dataSource: HttpDataSource.Factory,
    ): androidx.media3.exoplayer.source.MediaSource.Factory {
        val fastRetries = FastLiveLoadErrorPolicy(LOAD_ERROR_RETRY_COUNT, failFastOnNotFound = false)
        return when (format) {
            Format.DASH -> DashMediaSource.Factory(dataSource)
                .setFallbackTargetLiveOffsetMs(LIVE_TARGET_OFFSET_MS)
                .setLoadErrorHandlingPolicy(fastRetries)
            Format.HLS -> HlsMediaSource.Factory(dataSource)
                .setAllowChunklessPreparation(true)
                .setTimestampAdjusterInitializationTimeoutMs(3_000L)
                .setLoadErrorHandlingPolicy(FastLiveLoadErrorPolicy(LOAD_ERROR_RETRY_COUNT, failFastOnNotFound = true))
            Format.PROGRESSIVE -> ProgressiveMediaSource.Factory(dataSource, liveTsExtractors())
                .setLoadErrorHandlingPolicy(fastRetries)
            Format.GATEWAY -> throw IllegalArgumentException("Gateway URL must use WebView")
        }
    }

    private fun buildMediaItem(
        session: StreamSession,
        format: Format,
        headers: Map<String, String>,
    ): MediaItem {
        val builder = MediaItem.Builder()
            .setUri(session.mpdUrl)
            .setMimeType(
                when (format) {
                    Format.HLS -> "application/x-mpegurl"
                    Format.DASH -> "application/dash+xml"
                    Format.PROGRESSIVE, Format.GATEWAY -> null
                },
            )
        // Lock 1.0x speed on live HLS/DASH so Exo never time-stretches/scratches audio.
        // For DASH, sit ~12s behind the live edge (safe inside short DVR windows, never chasing tip).
        // For HLS, let HlsMediaSource use its natural 3-segment live edge instead of forcing a large
        // offset that pushes short 15-20s live playlists off the back edge into 404/BehindLiveWindow.
        if (format == Format.DASH) {
            builder.setLiveConfiguration(
                MediaItem.LiveConfiguration.Builder()
                    .setTargetOffsetMs(LIVE_TARGET_OFFSET_MS)
                    .setMinOffsetMs(LIVE_MIN_OFFSET_MS)
                    .setMaxOffsetMs(LIVE_MAX_OFFSET_MS)
                    .setMinPlaybackSpeed(LIVE_PLAYBACK_SPEED)
                    .setMaxPlaybackSpeed(LIVE_PLAYBACK_SPEED)
                    .build(),
            )
        } else if (format == Format.HLS) {
            builder.setLiveConfiguration(
                MediaItem.LiveConfiguration.Builder()
                    .setMinPlaybackSpeed(LIVE_PLAYBACK_SPEED)
                    .setMaxPlaybackSpeed(LIVE_PLAYBACK_SPEED)
                    .build(),
            )
        }
        if (session.drmType != DrmType.NONE) {
            builder.setDrmConfiguration(buildDrmConfiguration(session, licenseRequestHeaders(session, headers)))
        }
        return builder.build()
    }

    /**
     * License POST headers. The Nagra-style license server wants the auth header
     * (`nv-authorizations`) plus UA/Referer; extra browser headers (Origin, Accept…) are not
     * forwarded because some license servers answer them with HTTP 400.
     */
    private fun licenseRequestHeaders(
        session: StreamSession,
        mediaHeaders: Map<String, String>,
    ): Map<String, String> {
        val licenseAuth = PlayerRuntimeConfig.licenseAuthHeader
        val out = linkedMapOf<String, String>()
        fun take(source: Map<String, String>?, vararg names: String) {
            if (source == null) return
            for (wanted in names) {
                val entry = source.entries.firstOrNull { it.key.equals(wanted, ignoreCase = true) }
                if (entry != null && entry.value.isNotBlank()) {
                    out.keys.firstOrNull { it.equals(entry.key, ignoreCase = true) }?.let(out::remove)
                    out[entry.key] = entry.value
                    return
                }
            }
        }
        take(session.drmData.headers, licenseAuth)
        take(mediaHeaders, licenseAuth)
        if (out.keys.none { it.equals(licenseAuth, ignoreCase = true) }) {
            val auth = session.token.trim()
            if (auth.isNotEmpty() && session.licenseUrl.isNotBlank()) out[licenseAuth] = auth
        }
        take(mediaHeaders, "User-Agent")
        take(mediaHeaders, "Referer")
        take(mediaHeaders, "Authorization")
        if (out.keys.none { it.equals("User-Agent", ignoreCase = true) }) {
            out["User-Agent"] = PlayerRuntimeConfig.mediaUserAgent
        }
        return out
    }

    private fun buildDrmConfiguration(
        session: StreamSession,
        licenseHeaders: Map<String, String>,
    ): MediaItem.DrmConfiguration {
        return when (session.drmType) {
            DrmType.WIDEVINE, DrmType.WIDEVINE_L1, DrmType.WIDEVINE_L3 ->
                MediaItem.DrmConfiguration.Builder(C.WIDEVINE_UUID)
                    .setLicenseUri(session.licenseUrl.takeIf { it.isNotBlank() })
                    .setLicenseRequestHeaders(licenseHeaders)
                    .setMultiSession(true)
                    .build()
            DrmType.PLAYREADY ->
                MediaItem.DrmConfiguration.Builder(C.PLAYREADY_UUID)
                    .setLicenseUri(session.licenseUrl.takeIf { it.isNotBlank() })
                    .setLicenseRequestHeaders(licenseHeaders)
                    .setMultiSession(true)
                    .build()
            DrmType.CLEARKEY ->
                MediaItem.DrmConfiguration.Builder(C.CLEARKEY_UUID)
                    .setMultiSession(true)
                    .build()
            DrmType.NONE ->
                MediaItem.DrmConfiguration.Builder(C.WIDEVINE_UUID).build()
        }
    }

    private fun createDrmSessionManager(
        session: StreamSession,
        headers: Map<String, String>,
    ): DefaultDrmSessionManager {
        val licenseHeaders = licenseRequestHeaders(session, headers)
        return when (session.drmType) {
            DrmType.WIDEVINE, DrmType.WIDEVINE_L1, DrmType.WIDEVINE_L3 -> {
                // Prefer L3 on mobile — L1/HDCP keys fail on many devices (Huawei, budget SoCs)
                // with audio-only or black screen. Explicit L1 stays L1.
                val forceL3 = session.drmType != DrmType.WIDEVINE_L1
                val mediaDrmProvider = ExoMediaDrm.Provider { uuid ->
                    val drm = FrameworkMediaDrm.newInstance(uuid)
                    if (forceL3) {
                        try {
                            drm.setPropertyString("securityLevel", "L3")
                            Log.d(TAG, "Forced Widevine securityLevel=L3")
                        } catch (e: Exception) {
                            Log.w(TAG, "Cannot force L3: ${e.message}")
                        }
                    }
                    drm
                }
                DefaultDrmSessionManager.Builder()
                    .setUuidAndExoMediaDrmProvider(C.WIDEVINE_UUID, mediaDrmProvider)
                    .setMultiSession(true)
                    .setPlayClearSamplesWithoutKeys(true)
                    .build(buildLicenseCallback(session.licenseUrl, licenseHeaders))
            }
            DrmType.PLAYREADY ->
                DefaultDrmSessionManager.Builder()
                    .setUuidAndExoMediaDrmProvider(C.PLAYREADY_UUID, FrameworkMediaDrm.DEFAULT_PROVIDER)
                    .setMultiSession(true)
                    .setPlayClearSamplesWithoutKeys(true)
                    .build(buildLicenseCallback(session.licenseUrl, licenseHeaders))
            DrmType.CLEARKEY ->
                DefaultDrmSessionManager.Builder()
                    .setUuidAndExoMediaDrmProvider(C.CLEARKEY_UUID, FrameworkMediaDrm.DEFAULT_PROVIDER)
                    .setMultiSession(true)
                    .setPlayClearSamplesWithoutKeys(true)
                    .build(LocalMediaDrmCallback(buildClearKeyJson(session)))
            DrmType.NONE ->
                throw IllegalArgumentException("No DRM")
        }
    }

    private fun buildLicenseCallback(
        licenseUrl: String,
        licenseHeaders: Map<String, String>,
    ): HttpMediaDrmCallback {
        val callback = HttpMediaDrmCallback(
            licenseUrl,
            OrizonStreamClient.dataSourceFactory(licenseHeaders),
        )
        licenseHeaders.forEach { (name, value) ->
            callback.setKeyRequestProperty(name, value)
        }
        return callback
    }

    private fun preferredAudioLanguageAliases(preferred: String): List<String> {
        val p = preferred.trim().lowercase()
        return when {
            p == "en" || p.startsWith("en-") || p == "eng" ->
                listOf("en", "eng", "en-US", "en-GB", "sw", "swa")
            else ->
                listOf("sw", "swa", "sw-TZ", "sw-KE", "en", "eng")
        }
    }

    private fun buildClearKeyJson(session: StreamSession): ByteArray {
        val keys = session.drmData.keys
        if (keys.isNullOrEmpty()) {
            throw IllegalArgumentException("Invalid clearkey format. Expected: kid:key")
        }
        val keysArray = JSONArray()
        for (clearKey in keys) {
            keysArray.put(
                JSONObject()
                    .put("kty", "oct")
                    .put("kid", clearKey.kid)
                    .put("k", clearKey.k),
            )
        }
        return JSONObject()
            .put("keys", keysArray)
            .put("type", "temporary")
            .toString()
            .toByteArray(Charsets.UTF_8)
    }

    private fun buildHeaders(session: StreamSession): Map<String, String> {
        val sessionHeaders = LinkedHashMap<String, String>()
        session.drmData.headers?.let { sessionHeaders.putAll(it) }
        sessionHeaders.putAll(session.headers)
        // Resolver headers (UA, Referer, license auth) are used as they are: stripping the
        // Referer for a CDN manifest on the embed's own host would get it rejected.
        val licenseAuth = PlayerRuntimeConfig.licenseAuthHeader
        val hasLicenseAuth = sessionHeaders.keys.any { it.equals(licenseAuth, ignoreCase = true) } ||
            (session.token.isNotEmpty() && session.licenseUrl.isNotBlank())
        val headers: MutableMap<String, String> = if (hasLicenseAuth) {
            LinkedHashMap(sessionHeaders).also { h ->
                if (h.keys.none { it.equals("User-Agent", ignoreCase = true) }) {
                    h["User-Agent"] = PlayerRuntimeConfig.mediaUserAgent
                }
                if (session.token.isNotEmpty() &&
                    h.keys.none { it.equals(licenseAuth, ignoreCase = true) }
                ) {
                    h[licenseAuth] = session.token
                }
            }
        } else {
            PlaybackHttpHeaders.merge(sessionHeaders, session.mpdUrl).also { h ->
                if (session.token.isNotEmpty() &&
                    h.keys.none { it.equals("Authorization", ignoreCase = true) }
                ) {
                    h["Authorization"] = "Bearer ${session.token}"
                }
            }
        }
        Log.i(TAG, "request headers keys=${headers.keys.sorted()}")
        return headers
    }

    companion object {
        private const val TAG = "OrizonPlayerFactory"
        // Fast start (~0.8s) with a deep 18-50s cushion so network hiccups never flash BUFFERING,
        // and quick 2.0s rebuffer recovery if a drop ever occurs. Speed stays locked at 1.0x so
        // audio is never resampled/scratched.
        private const val MIN_BUFFER_MS = 18_000
        private const val MAX_BUFFER_MS = 50_000
        private const val BUFFER_FOR_PLAYBACK_MS = 800
        private const val BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_MS = 2_000
        private const val BACK_BUFFER_MS = 5_000
        private const val MAX_DROPPED_VIDEO_FRAMES_TO_NOTIFY = 50
        // Sit comfortably inside the live window (12s) — safe for short live DVR windows
        // while never chasing the unstable tip.
        private const val LIVE_TARGET_OFFSET_MS = 12_000L
        private const val LIVE_MIN_OFFSET_MS = 6_000L
        private const val LIVE_MAX_OFFSET_MS = 45_000L
        private const val LIVE_PLAYBACK_SPEED = 1f
        private const val LOAD_ERROR_RETRY_COUNT = 8
        private const val VIDEO_JOIN_MS = 10_000L
        private const val LATE_FRAME_GRACE_US = 2_500_000L

        /** One program, non-IDR frames allowed — typical of raw HTTP MPEG-TS. */
        private fun liveTsExtractors(): DefaultExtractorsFactory {
            return DefaultExtractorsFactory()
                .setTsExtractorMode(TsExtractor.MODE_SINGLE_PMT)
                .setTsExtractorFlags(
                    DefaultTsPayloadReaderFactory.FLAG_ALLOW_NON_IDR_KEYFRAMES or
                        DefaultTsPayloadReaderFactory.FLAG_DETECT_ACCESS_UNITS,
                )
                .setTsExtractorTimestampSearchBytes(TsExtractor.TS_PACKET_SIZE * 3_000)
        }

        private fun initialBitrateForHeight(maxHeight: Int): Long = when {
            maxHeight <= 240 -> 400_000L
            maxHeight <= 360 -> 800_000L
            maxHeight <= 480 -> 1_400_000L
            maxHeight <= 720 -> 2_500_000L
            else -> 3_500_000L
        }
    }
}

/** Keeps a short queue of audio so a device stall does not click. */
@OptIn(UnstableApi::class)
private object SteadyAudioBuffer : DefaultAudioSink.AudioTrackBufferSizeProvider {
    override fun getBufferSizeInBytes(
        minBufferSizeInBytes: Int,
        encoding: Int,
        outputMode: Int,
        pcmFrameSize: Int,
        sampleRate: Int,
        bitrate: Int,
        maxAudioTrackPlaybackSpeed: Double,
    ): Int {
        val recommended = DefaultAudioSink.AudioTrackBufferSizeProvider.DEFAULT.getBufferSizeInBytes(
            minBufferSizeInBytes,
            encoding,
            outputMode,
            pcmFrameSize,
            sampleRate,
            bitrate,
            maxAudioTrackPlaybackSpeed,
        )
        val cushion = if (pcmFrameSize > 0 && sampleRate > 0) {
            (sampleRate.toLong() * pcmFrameSize * CUSHION_MS / 1_000L).toInt()
        } else {
            minBufferSizeInBytes
        }
        return maxOf(recommended, cushion, minBufferSizeInBytes)
    }

    // ~450ms of PCM: large enough to absorb brief decoder/network stalls without AudioTrack clicks,
    // while keeping initial audio start and A/V sync crisp (2.5s added startup lag on many devices).
    private const val CUSHION_MS = 450L
}

/**
 * Fast-recovering retry policy for live streams:
 * - Short backoff starting at 250ms (capped at 3s) instead of ExoPlayer's slow 1s/2s/3s/5s default.
 * - On HLS, 404/410 means a live segment expired or the CDN host rotated: fail fast so Exo
 *   immediately refreshes the playlist instead of retrying a dead segment URL.
 */
@OptIn(UnstableApi::class)
private class FastLiveLoadErrorPolicy(
    minRetries: Int,
    private val failFastOnNotFound: Boolean,
) : DefaultLoadErrorHandlingPolicy(minRetries) {
    override fun getRetryDelayMsFor(loadErrorInfo: LoadErrorHandlingPolicy.LoadErrorInfo): Long {
        val code = (loadErrorInfo.exception as? HttpDataSource.InvalidResponseCodeException)
            ?.responseCode
        if (failFastOnNotFound && (code == 404 || code == 410)) return C.TIME_UNSET
        if (code == 401 || code == 403) return C.TIME_UNSET
        val base = super.getRetryDelayMsFor(loadErrorInfo)
        if (base == C.TIME_UNSET) return C.TIME_UNSET
        val shift = (loadErrorInfo.errorCount - 1).coerceIn(0, 4)
        return (250L shl shift).coerceAtMost(3_000L)
    }
}
