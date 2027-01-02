package com.fqapp.fqapp

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import java.io.File

/** Auxiliary output only. Never request audio focus or publish a media session. */
internal class NarrationLoop(
    private val allowed: Set<String>,
    private val onFailure: () -> Unit,
    private val onCompleted: ((String) -> Unit)? = null,
    private val createPlayer: () -> MediaPlayer = { MediaPlayer() },
) {
    private var player: MediaPlayer? = null
    private var track: String? = null
    private var source: String? = null
    private var gain = 0f
    private var prepared = false
    private var held = false
    var manuallyPaused = false
        private set
    private var selectionRevision = 0L
    private var resumeTrack: String? = null
    private var resumePosition = 0

    fun reset() {
        release()
        resumeTrack = null
        resumePosition = 0
        manuallyPaused = false
    }

    fun setPaused(paused: Boolean, applyNow: Boolean = true) {
        manuallyPaused = paused
        if (applyNow) syncPlayback()
    }

    fun authorize(allowed: Boolean) {
        held = !allowed
        syncPlayback()
    }

    private fun syncPlayback() {
        val current = player ?: return
        if (!prepared) return
        try {
            if (held || manuallyPaused) {
                if (current.isPlaying) current.pause()
            } else if (!current.isPlaying) current.start()
        } catch (_: IllegalStateException) { onFailure() }
    }

    fun hold() {
        held = true
        syncPlayback()
    }

    fun update(context: Context, key: String?, level: Float, resolve: (String) -> String) {
        gain = level.coerceIn(0f, .6f)
        if (key == null || key !in allowed || gain == 0f) {
            release()
            return
        }
        if (track == key && player != null) {
            if (prepared) {
                player?.setVolume(gain, gain)
                if (held && !manuallyPaused) player?.start()
            }
            held = false
            return
        }
        release()
        val next = createPlayer()
        selectionRevision++
        player = next
        track = key
        try {
            next.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            context.assets.openFd(resolve("assets/narration/$key.m4a")).use {
                next.setDataSource(it.fileDescriptor, it.startOffset, it.length)
            }
            next.isLooping = true
            next.setOnErrorListener { failed, _, _ ->
                if (player === failed) onFailure()
                true
            }
            next.setOnPreparedListener {
                if (player === it) {
                    prepared = true
                    try {
                        it.setVolume(gain, gain)
                        if (!held && !manuallyPaused) it.start()
                    } catch (_: IllegalStateException) {
                        onFailure()
                    }
                }
            }
            next.prepareAsync()
        } catch (error: Exception) {
            release()
            throw error
        }
    }

    /** A local layer uses an owned copy or an authorized SAF reference. */
    fun updateLocal(context: Context, path: String, id: String, level: Float, loop: Boolean,
                    allowedToPlay: Boolean = true, referenceRoot: String? = null) {
        gain = level.coerceIn(0f, .6f)
        val reference = path.startsWith("content:")
        val file = if (reference) null else File(path).canonicalFile
        if (reference) require(ReadAloudMusicLibraryBridge.isRegistered(context, id, path) ||
            referenceRoot != null && ReadAloudMusicLibraryBridge.canRead(context, referenceRoot, path)) { "音频引用失效，请重新定位或授权" }
        else {
            val owned = File(context.filesDir, "read-aloud-music").canonicalFile
            require(file != null && file.parentFile == owned && file.isFile) { "Local background track is unavailable" }
        }
        val key = "local:$id"
        if (track == key && source == path && player != null) {
            player?.isLooping = loop
            if (prepared) {
                player?.setVolume(gain, gain)
            }
            held = !allowedToPlay
            syncPlayback()
            return
        }
        release()
        val next = createPlayer()
        selectionRevision++
        player = next
        track = key
        source = path
        held = !allowedToPlay
        try {
            next.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            if (reference) next.setDataSource(context, Uri.parse(path)) else next.setDataSource(file!!.absolutePath)
            next.isLooping = loop
            next.setOnErrorListener { failed, _, _ ->
                if (player === failed) { release(); onFailure() }
                true
            }
            next.setOnCompletionListener { finished ->
                if (player === finished && !held && !manuallyPaused) {
                    held = true
                    onCompleted?.invoke(id)
                }
            }
            next.setOnPreparedListener {
                if (player === it) {
                    prepared = true
                    try {
                        it.setVolume(gain, gain)
                        if (resumeTrack == key && resumePosition > 0) {
                            it.seekTo(resumePosition.coerceAtMost(it.duration.coerceAtLeast(0)))
                        }
                        if (!held && !manuallyPaused) it.start()
                    } catch (_: IllegalStateException) { onFailure() }
                }
            }
            next.prepareAsync()
        } catch (error: Exception) { release(); throw error }
    }

    /**
     * Streams a temporary platform media address with its required headers.
     * Only HTTPS/HTTP URLs on the two supported music platform domains are
     * accepted; credentials never enter the queue or logs.
     */
    fun updateRemote(context: Context, url: String, id: String, headers: Map<String, String>,
                     level: Float, loop: Boolean, allowedToPlay: Boolean = true) {
        gain = level.coerceIn(0f, .6f)
        require(isOnlineUrl(url)) { "在线音频地址无效" }
        val key = "remote:$id"
        if (track == key && source == url && player != null) {
            player?.isLooping = loop
            if (prepared) {
                player?.setVolume(gain, gain)
            }
            held = !allowedToPlay
            syncPlayback()
            return
        }
        release()
        val next = createPlayer()
        selectionRevision++
        player = next
        track = key
        source = url
        held = !allowedToPlay
        try {
            next.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            next.setDataSource(context, Uri.parse(url), headers.takeIf { it.isNotEmpty() })
            next.isLooping = loop
            next.setOnErrorListener { failed, _, _ ->
                if (player === failed) { release(); onFailure() }
                true
            }
            next.setOnCompletionListener { finished ->
                if (player === finished && !held && !manuallyPaused) {
                    held = true
                    onCompleted?.invoke(id)
                }
            }
            next.setOnPreparedListener {
                if (player === it) {
                    prepared = true
                    try {
                        it.setVolume(gain, gain)
                        if (resumeTrack == key && source == url && resumePosition > 0) {
                            it.seekTo(resumePosition.coerceAtMost(it.duration.coerceAtLeast(0)))
                        }
                        if (!held && !manuallyPaused) it.start()
                    } catch (_: IllegalStateException) { onFailure() }
                }
            }
            next.prepareAsync()
        } catch (error: Exception) { release(); throw error }
    }

    fun release() {
        val previous = player
        if (prepared && (track.orEmpty().startsWith("local:") || track.orEmpty().startsWith("remote:"))) {
            try {
                resumeTrack = track
                resumePosition = previous?.currentPosition ?: 0
            } catch (_: IllegalStateException) { }
        }
        if (previous != null || track != null) selectionRevision++
        player = null
        track = null
        source = null
        prepared = false
        held = false
        previous?.release()
    }

    fun snapshot(): Map<String, Any?> {
        val identifier = track?.let { raw ->
            when {
                raw.startsWith("local:") -> raw.removePrefix("local:")
                raw.startsWith("remote:") -> raw.removePrefix("remote:")
                else -> raw
            }
        }
        val identity = mapOf("trackId" to identifier,
            "revision" to selectionRevision, "manualPaused" to manuallyPaused,
            "loading" to (player != null && !prepared), "seekable" to prepared)
        return try { identity + mapOf(
            "position" to if (prepared) player?.currentPosition ?: 0 else 0,
            "duration" to if (prepared) player?.duration ?: 0 else 0,
            "playing" to (prepared && player?.isPlaying == true)) }
        catch (_: IllegalStateException) { identity }
    }

    fun seek(id: String, milliseconds: Int, revision: Long? = null) {
        if (!prepared) return
        if (track != "local:$id" && track != "remote:$id") return
        if (revision != null && revision != selectionRevision) return
        val current = player ?: return
        current.seekTo(milliseconds.coerceIn(0, current.duration.coerceAtLeast(0)))
    }

    private companion object {
        private val MEDIA_DOMAINS = listOf("163.com", "126.net", "127.net", "163yun.com", "qq.com")

        fun isOnlineUrl(value: String): Boolean {
            val uri = Uri.parse(value)
            val scheme = uri.scheme?.lowercase() ?: return false
            if (uri.userInfo != null) return false
            if (scheme == "https") {
                if (uri.port != -1 && uri.port != 443) return false
            } else if (scheme == "http") {
                if (uri.port != -1 && uri.port != 80) return false
            } else return false
            val host = uri.host?.lowercase() ?: return false
            return MEDIA_DOMAINS.any { host == it || host.endsWith(".$it") }
        }
    }
}
