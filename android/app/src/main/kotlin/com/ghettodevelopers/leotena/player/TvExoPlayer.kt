package com.ghettodevelopers.leotena.player

import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.LayoutInflater
import android.view.View
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import com.ghettodevelopers.leotena.R
import com.ghettodevelopers.leotena.domain.model.StreamSession
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

@UnstableApi
class TvExoPlayerFactory(
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *> ?: emptyMap<String, Any?>()
        return TvExoPlayerView(context, messenger, viewId, params)
    }
}

@UnstableApi
private class TvExoPlayerView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    params: Map<*, *>,
) : PlatformView, Player.Listener {
    private val channel = MethodChannel(
        messenger,
        "com.ghettodevelopers.leotena/exo_player_$viewId",
    )
    private val factory = OrizonPlayerFactory(context)
    private val player: ExoPlayer = factory.createPlayer()
    private val playerView = LayoutInflater.from(context)
        .inflate(R.layout.tv_exo_player, null) as PlayerView
    private val handler = Handler(Looper.getMainLooper())
    private val session: StreamSession
    private var released = false
    private var playingSent = false
    private var handling = false
    private var audioFallbackApplied = false
    private var liveEdgeJumps = 0
    private var playlistResetReloads = 0
    private var networkRetries = 0
    private var staleSegmentReloads = 0
    private var hardReloads = 0

    init {
        session = StreamSessionBuilder.fromFlutterBundle(Bundle().apply {
            putString("url", params["url"]?.toString().orEmpty())
            putString("licenseUrl", "")
            putString("token", "")
            putString("drmType", params["drmType"]?.toString().orEmpty().ifEmpty { "NONE" })
            putString("clearKeyHex", params["clearKeyHex"]?.toString().orEmpty())
            putString("headersJson", params["headersJson"]?.toString().orEmpty())
            putString("audioLanguage", "sw")
        })
        player.addListener(this)
        playerView.player = player
        playerView.setKeepContentOnPlayerReset(true)
        channel.setMethodCallHandler { call, result ->
            if (call.method == "sync") {
                if (player.playbackState == Player.STATE_READY) sendPlaying()
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        startPlayback()
    }

    override fun getView(): View = playerView

    override fun dispose() {
        released = true
        handler.removeCallbacksAndMessages(null)
        channel.setMethodCallHandler(null)
        player.removeListener(this)
        playerView.player = null
        player.release()
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        if (playbackState == Player.STATE_READY) {
            handler.removeCallbacks(bufferWatchdog)
            sendPlaying()
            liveEdgeJumps = 0
            playlistResetReloads = 0
            networkRetries = 0
            staleSegmentReloads = 0
            hardReloads = 0
            return
        }
        if (playbackState == Player.STATE_BUFFERING && playingSent) {
            handler.removeCallbacks(bufferWatchdog)
            handler.postDelayed(bufferWatchdog, BUFFER_STALL_MS)
        }
    }

    override fun onTracksChanged(tracks: Tracks) {
        if (audioFallbackApplied) return
        val audioGroups = tracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO }
        if (audioGroups.isEmpty() || audioGroups.any { it.isSelected }) return
        audioFallbackApplied = true
        player.trackSelectionParameters = player.trackSelectionParameters
            .buildUpon()
            .setPreferredAudioLanguage(null)
            .build()
    }

    override fun onPlayerError(error: PlaybackException) {
        if (released || handling) return
        if (isBehindLiveWindow(error)) {
            recoverLiveEdge()
            return
        }
        if (isStaleSegment(error)) {
            reloadSoon(STALE_SEGMENT_RELOAD_MS, "segment expired")
            return
        }
        if (factory.isHlsPlaylistReset(error) && playlistResetReloads < MAX_PLAYLIST_RESET_RELOADS) {
            playlistResetReloads += 1
            Log.w(TAG, "playlist restarted — reload $playlistResetReloads")
            startPlayback(restart = true)
            return
        }
        if (isNetworkFailure(error) && networkRetries < MAX_NETWORK_RETRIES) {
            networkRetries += 1
            val delayMs = (1_500L * networkRetries).coerceAtMost(8_000L)
            reloadSoon(delayMs, "network retry $networkRetries")
            return
        }
        if (!playingSent && hardReloads >= MAX_HARD_RELOADS) {
            channel.invokeMethod("error", error.message ?: "Imeshindwa kucheza")
            return
        }
        hardReloads += 1
        reloadSoon(1_200L, "reload $hardReloads")
    }

    private val bufferWatchdog = Runnable {
        if (released || player.playbackState != Player.STATE_BUFFERING) return@Runnable
        Log.w(TAG, "buffer stalled — jumping to the live edge")
        recoverLiveEdge()
    }

    private fun startPlayback(restart: Boolean = false) {
        if (released) return
        handling = false
        try {
            if (restart && player.mediaItemCount > 0) {
                player.stop()
                player.clearMediaItems()
            }
            factory.play(player, session)
        } catch (error: Exception) {
            channel.invokeMethod("error", error.message ?: "Imeshindwa kucheza")
        }
    }

    private fun recoverLiveEdge() {
        if (released) return
        if (liveEdgeJumps >= MAX_LIVE_EDGE_JUMPS) {
            liveEdgeJumps = 0
            reloadSoon(800L, "live edge exhausted")
            return
        }
        liveEdgeJumps += 1
        handling = true
        handler.post {
            if (released) return@post
            handling = false
            player.seekToDefaultPosition()
            player.prepare()
            player.playWhenReady = true
        }
    }

    private fun reloadSoon(delayMs: Long, reason: String) {
        if (released) return
        handling = true
        Log.w(TAG, reason)
        handler.postDelayed({
            if (released) return@postDelayed
            startPlayback(restart = true)
        }, delayMs)
    }

    private fun sendPlaying() {
        if (playingSent || released) return
        playingSent = true
        channel.invokeMethod("playing", null)
    }

    private fun isBehindLiveWindow(error: PlaybackException): Boolean {
        if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) return true
        return generateSequence(error.cause) { it.cause }
            .any { it.javaClass.simpleName == "BehindLiveWindowException" }
    }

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

    companion object {
        private const val TAG = "TvExoPlayer"
        private const val BUFFER_STALL_MS = 8_000L
        private const val STALE_SEGMENT_RELOAD_MS = 1_200L
        private const val MAX_LIVE_EDGE_JUMPS = 6
        private const val MAX_PLAYLIST_RESET_RELOADS = 8
        private const val MAX_NETWORK_RETRIES = 8
        private const val MAX_HARD_RELOADS = 4
    }
}
