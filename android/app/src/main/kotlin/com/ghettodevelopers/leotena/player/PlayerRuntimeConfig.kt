package com.ghettodevelopers.leotena.player

/**
 * Fixed player identity shared by the header builders and the gateway resolver.
 * Leotena always identifies itself with its own package id; it never borrows another app's.
 */
object PlayerRuntimeConfig {
    /** This app's own package id, sent as `X-Requested-With` to embed / gateway pages. */
    const val APP_PACKAGE = "com.ghettodevelopers.leotena"

    /** Browser-like UA for HTML pages, embed pages and `player.php` calls. */
    const val PAGE_USER_AGENT =
        "Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) " +
            "Chrome/124.0.0.0 Mobile Safari/537.36"

    /** UA for media requests that expect a player (ExoPlayer) rather than a browser. */
    const val MEDIA_USER_AGENT = "ExoPlayer"

    /** Header carrying the Widevine license auth token (Nagra). */
    const val LICENSE_AUTH_HEADER = "nv-authorizations"

    val pageUserAgent: String get() = PAGE_USER_AGENT
    val mediaUserAgent: String get() = MEDIA_USER_AGENT
    val licenseAuthHeader: String get() = LICENSE_AUTH_HEADER

    fun packageMarker(): String = APP_PACKAGE
}
