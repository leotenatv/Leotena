package com.ghettodevelopers.leotena

import android.app.Activity
import android.view.WindowManager

/**
 * Bloc ma screenshot na sehemu nyingi za kurekodi skrini (Android [FLAG_SECURE]).
 * Debug builds skip it so real Play Store screenshots can be captured.
 */
internal fun Activity.enableScreenshotBlocking() {
    if (BuildConfig.DEBUG) return
    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
}
