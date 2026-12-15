package com.ghettodevelopers.leotena

import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.WebView
import com.ghettodevelopers.leotena.player.OrizonStreamClient
import com.ghettodevelopers.leotena.player.PlaybackPreferences
import com.ghettodevelopers.leotena.player.TvExoPlayerFactory
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val NATIVE_PLAYER_REQUEST = 48291
    }

    private val nativePlayerChannel = "com.ghettodevelopers.leotena/native_player"
    private var nativeOpenResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableScreenshotBlocking()
        // Warm WebView engine & cookie store so gateway failover starts fast on first click.
        Handler(Looper.getMainLooper()).post {
            try {
                CookieManager.getInstance().setAcceptCookie(true)
                WebView(applicationContext).apply {
                    settings.javaScriptEnabled = true
                    loadUrl("about:blank")
                    destroy()
                }
            } catch (_: Exception) {
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == NATIVE_PLAYER_REQUEST) {
            completeNativeOpen()
        }
    }

    private fun completeNativeOpen() {
        val pending = nativeOpenResult ?: return
        nativeOpenResult = null
        try {
            pending.success(null)
        } catch (_: Exception) {
            // Already replied or engine torn down — never crash Flutter.
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.ghettodevelopers.leotena/integrity")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "inspect" -> result.success(IntegrityCheck.inspect(this))
                    "openAppSettings" -> result.success(
                        IntegrityCheck.openAppSettings(this, call.argument<String>("packageName").orEmpty()),
                    )
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.ghettodevelopers.leotena/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isTelevision" -> result.success(isTelevision())
                    else -> result.notImplemented()
                }
            }

        flutterEngine.platformViewsController.registry.registerViewFactory(
            "leotena/exo_player",
            TvExoPlayerFactory(flutterEngine.dartExecutor.binaryMessenger),
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, nativePlayerChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "open" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<String, Any?>
                        if (args == null) {
                            result.error("bad_args", "Expected map", null)
                            return@setMethodCallHandler
                        }
                        // Only one native open at a time.
                        if (nativeOpenResult != null) {
                            result.error("busy", "Player already open", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val streamUrl = args["url"]?.toString().orEmpty()
                            // Warm DNS + TCP + TLS while the player Activity launches.
                            if (streamUrl.isNotBlank()) OrizonStreamClient.preconnect(streamUrl)
                            val intent = Intent(this, OrizonPlayerActivity::class.java)
                            intent.putExtra("url", streamUrl)
                            intent.putExtra("licenseUrl", args["licenseUrl"]?.toString().orEmpty())
                            intent.putExtra("token", args["token"]?.toString().orEmpty())
                            intent.putExtra(
                                "drmType",
                                args["drmType"]?.toString().orEmpty().ifEmpty { "NONE" },
                            )
                            val mergedClearKey = sequenceOf(
                                args["clearKeyHex"]?.toString(),
                                args["drmClearKey"]?.toString(),
                                args["drm_clear_key"]?.toString(),
                            ).firstOrNull { !it.isNullOrBlank() }.orEmpty()
                            intent.putExtra("clearKeyHex", mergedClearKey)
                            intent.putExtra("headersJson", args["headersJson"]?.toString().orEmpty())
                            intent.putExtra("playbackEngine", args["playbackEngine"]?.toString().orEmpty())
                            intent.putExtra(
                                "fallbackStreamsJson",
                                args["fallbackStreamsJson"]?.toString().orEmpty(),
                            )
                            intent.putExtra(
                                "audioLanguage",
                                args["audioLanguage"]?.toString().orEmpty().ifEmpty { "sw" },
                            )
                            intent.putExtra(
                                "dataSaver",
                                args["dataSaver"] == true ||
                                    args["dataSaver"]?.toString()?.equals("true", ignoreCase = true) == true,
                            )
                            intent.putExtra(
                                "defaultQuality",
                                args["defaultQuality"]?.toString().orEmpty().ifEmpty { "360p" },
                            )
                            intent.putExtra(
                                "videoZoomMode",
                                args["videoZoomMode"]?.toString().orEmpty().ifEmpty { "contain" },
                            )
                            nativeOpenResult = result
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, NATIVE_PLAYER_REQUEST)
                        } catch (e: Exception) {
                            nativeOpenResult = null
                            result.error(
                                "native_open_failed",
                                e.message ?: "Failed to open player",
                                null,
                            )
                        }
                    }
                    "preconnect" -> {
                        val url = call.argument<String>("url").orEmpty()
                        if (url.isNotBlank()) OrizonStreamClient.preconnect(url)
                        result.success(null)
                    }
                    "syncPlaybackPreferences" -> {
                        @Suppress("UNCHECKED_CAST")
                        val args = call.arguments as? Map<String, Any?>
                        if (args == null) {
                            result.error("bad_args", "Expected map", null)
                            return@setMethodCallHandler
                        }
                        PlaybackPreferences.update(
                            dataSaver = args["dataSaver"] == true ||
                                args["dataSaver"]?.toString()?.equals("true", ignoreCase = true) == true,
                            defaultQuality = args["defaultQuality"]?.toString().orEmpty().ifEmpty { "360p" },
                            videoZoomMode = args["videoZoomMode"]?.toString().orEmpty().ifEmpty { "contain" },
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun isTelevision(): Boolean {
        val pm = packageManager
        if (pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK)) return true
        if (pm.hasSystemFeature("android.hardware.type.television")) return true
        val uiType = resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK
        if (uiType == Configuration.UI_MODE_TYPE_TELEVISION) return true
        return !pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
    }
}
