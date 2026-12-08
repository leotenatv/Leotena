package com.ghettodevelopers.leotena.player

import com.ghettodevelopers.leotena.domain.model.StreamQuality

/** Viewer playback prefs pushed from Flutter settings (quality, zoom, data saver). */
data class PlaybackPreferences(
    val dataSaver: Boolean = false,
    val defaultQuality: String = "360p",
    val videoZoomMode: String = "contain",
) {
    fun maxVideoHeight(): Int {
        if (dataSaver) return 360
        return when (defaultQuality.lowercase().trim()) {
            "240p", "240" -> 240
            "360p", "360", "" -> 360
            "480p", "480" -> 480
            "720p", "720" -> 720
            "1080p", "1080" -> 1080
            "auto" -> Int.MAX_VALUE
            else -> 360
        }
    }

    companion object {
        private var cached = PlaybackPreferences()

        fun fromQuality(quality: StreamQuality, dataSaver: Boolean = false): PlaybackPreferences {
            val q = when (quality) {
                StreamQuality.AUTO -> "auto"
                StreamQuality.QUALITY_240P -> "240p"
                StreamQuality.QUALITY_360P -> "360p"
                StreamQuality.QUALITY_480P -> "480p"
                StreamQuality.QUALITY_720P -> "720p"
                StreamQuality.QUALITY_1080P -> "1080p"
            }
            return PlaybackPreferences(dataSaver = dataSaver, defaultQuality = q)
        }

        fun parseQuality(raw: String?): StreamQuality = when (raw?.trim()?.lowercase()) {
            "auto", "abr" -> StreamQuality.AUTO
            "240p", "240" -> StreamQuality.QUALITY_240P
            "360p", "360", "", null -> StreamQuality.QUALITY_360P
            "480p", "480" -> StreamQuality.QUALITY_480P
            "720p", "720" -> StreamQuality.QUALITY_720P
            "1080p", "1080" -> StreamQuality.QUALITY_1080P
            else -> StreamQuality.QUALITY_360P
        }

        fun update(
            dataSaver: Boolean,
            defaultQuality: String,
            videoZoomMode: String,
        ) {
            cached = PlaybackPreferences(
                dataSaver = dataSaver,
                defaultQuality = defaultQuality.ifBlank { "360p" },
                videoZoomMode = videoZoomMode.ifBlank { "contain" },
            )
        }

        fun current(): PlaybackPreferences = cached
    }
}
