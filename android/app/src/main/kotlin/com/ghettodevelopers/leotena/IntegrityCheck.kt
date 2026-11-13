package com.ghettodevelopers.leotena

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Debug
import android.provider.Settings
import java.io.BufferedReader
import java.io.FileReader
import java.util.Locale

object IntegrityCheck {
    private val hostilePackages = listOf(
        "com.reqable.android",
        "com.guoshi.httpcanary",
        "com.guoshi.httpcanary.premium",
        "app.greyshirts.sslcapture",
        "tech.httptoolkit.android.v1",
        "com.emanuelef.remote_capture",
        "com.minhui.networkcapture",
        "jp.co.taosoftware.android.packetcapture",
        "com.egorovandreyrm.pcapremote",
        "org.proxydroid",
        "org.sandroproxy.drony",
        "com.evozi.injector",
        "com.chelpus.lackypatch",
        "com.dimonvideo.luckypatcher",
        "com.forpda.lp",
        "com.android.vending.billing.InAppBillingService.LACK",
        "com.android.vending.billing.InAppBillingService.LOCK",
        "com.android.vending.billing.InAppBillingService.LUCK",
        "de.robv.android.xposed.installer",
        "org.meowcat.edxposed.manager",
        "org.lsposed.manager",
    )

    /**
     * HttpCanary, Reqable, PCAPdroid, Packet Capture and HTTP Toolkit all capture traffic
     * through Android's VpnService, and renamed or cloned copies dodge the package list.
     * An active VPN is the signal that cannot be renamed. Set this to false to let
     * people use ordinary VPNs again.
     */
    private const val BLOCK_ACTIVE_VPN = true

    fun inspect(context: Context): Map<String, Any> {
        val apps = hostileApps(context)
        val reason = when {
            apps.isNotEmpty() -> "app"
            proxyConfigured(context) -> "proxy"
            BLOCK_ACTIVE_VPN && vpnActive(context) -> "vpn"
            tampered(context) -> "tamper"
            else -> ""
        }
        return mapOf(
            "blocked" to reason.isNotEmpty(),
            "reason" to reason,
            "apps" to apps.map { mapOf("packageName" to it.first, "label" to it.second) },
        )
    }

    /** Opens the system settings page of a flagged app so the user can disable or remove it. */
    fun openAppSettings(context: Context, packageName: String): Boolean {
        if (packageName !in hostilePackages) return false
        return try {
            val intent = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", packageName, null),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun hostileApps(context: Context): List<Pair<String, String>> {
        return hostilePackages.mapNotNull { packageName ->
            if (!installed(context, packageName)) return@mapNotNull null
            val label = try {
                context.packageManager
                    .getApplicationLabel(context.packageManager.getApplicationInfo(packageName, 0))
                    .toString()
            } catch (_: Exception) {
                packageName
            }
            packageName to label
        }
    }

    private fun vpnActive(context: Context): Boolean {
        return try {
            val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return false
            manager.allNetworks.any { network ->
                manager.getNetworkCapabilities(network)
                    ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun installed(context: Context, packageName: String): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= 33) {
                context.packageManager.getPackageInfo(
                    packageName,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                context.packageManager.getPackageInfo(packageName, 0)
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun proxyConfigured(context: Context): Boolean {
        val propertyHost = listOf("http.proxyHost", "https.proxyHost")
            .any { !System.getProperty(it).isNullOrBlank() }
        if (propertyHost) return true
        val global = Settings.Global.getString(context.contentResolver, "http_proxy")
        return !global.isNullOrBlank() && global != ":0" && !global.equals("null", ignoreCase = true)
    }

    private fun tampered(context: Context): Boolean {
        if (mapsHooked()) return true
        if (BuildConfig.DEBUG) return false
        val debuggable = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        if (debuggable) return true
        if (Debug.isDebuggerConnected() || Debug.waitingForDebugger()) return true
        return tracerAttached()
    }

    private fun tracerAttached(): Boolean {
        return try {
            BufferedReader(FileReader("/proc/self/status")).use { reader ->
                var line = reader.readLine()
                while (line != null) {
                    if (line.startsWith("TracerPid:")) {
                        return line.substringAfter(":").trim() != "0"
                    }
                    line = reader.readLine()
                }
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun mapsHooked(): Boolean {
        return try {
            BufferedReader(FileReader("/proc/self/maps")).use { reader ->
                var line = reader.readLine()
                var seen = 0
                while (line != null && seen < 4000) {
                    val lower = line.lowercase(Locale.US)
                    if (lower.contains("frida") ||
                        lower.contains("xposed") ||
                        lower.contains("substrate") ||
                        lower.contains("libgadget")
                    ) {
                        return true
                    }
                    line = reader.readLine()
                    seen++
                }
                false
            }
        } catch (_: Exception) {
            false
        }
    }
}
