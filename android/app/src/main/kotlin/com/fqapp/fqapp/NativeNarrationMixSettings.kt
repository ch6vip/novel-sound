package com.fqapp.fqapp

import java.net.URI
import org.json.JSONArray
import org.json.JSONObject

/** Only local identifiers cross the plan boundary. Playback verifies ownership and SAF grants. */
internal data class NativeNarrationMixTrack(val path: String = "", val id: String = "") {
    fun toJson(): JSONObject = JSONObject().apply {
        if (valid(path, id)) {
            put("path", path)
            put("id", id)
        }
    }

    companion object {
        private const val MAX_PATH_CHARS = 8192
        private const val MAX_ID_CHARS = 512

        fun fromJson(value: JSONObject?): NativeNarrationMixTrack {
            if (value == null || value.length() > 2) return NativeNarrationMixTrack()
            val keys = value.keys()
            while (keys.hasNext()) if (keys.next() !in setOf("path", "id")) return NativeNarrationMixTrack()
            val path = value.opt("path") as? String ?: return NativeNarrationMixTrack()
            val id = value.opt("id") as? String ?: return NativeNarrationMixTrack()
            return if (valid(path, id)) NativeNarrationMixTrack(path, id) else NativeNarrationMixTrack()
        }

        private fun valid(path: String, id: String): Boolean {
            if (path.isBlank() || path.length > MAX_PATH_CHARS || id.isBlank() || id.length > MAX_ID_CHARS ||
                path.any { it.code < 32 || it.code == 127 } || id.any { it.code < 32 || it.code == 127 } ||
                id.startsWith("http:", true) || id.startsWith("https:", true)) return false
            if (path.startsWith("/") && !path.startsWith("//")) return true
            if (!path.startsWith("content://")) return false
            return try {
                val uri = URI(path)
                uri.scheme == "content" && !uri.rawAuthority.isNullOrBlank() && uri.rawUserInfo == null &&
                    !uri.rawPath.isNullOrEmpty() && uri.rawQuery == null && uri.rawFragment == null
            } catch (_: Exception) { false }
        }
    }
}

/** Invalid auxiliary settings never prevent the speech queue from loading. */
internal data class NativeNarrationMixSettings(
    val score: String = "off",
    val effect: String = "off",
    val musicVolume: Float = .22f,
    val effectVolume: Float = .16f,
    val musicMode: String = "list",
    val localEnabled: Boolean = false,
    val localIndex: Int = 0,
    val localQueue: List<NativeNarrationMixTrack> = emptyList(),
) {
    fun toJson(): JSONObject = JSONObject()
        .put("score", choice(score, SCORES, "off"))
        .put("effect", choice(effect, EFFECTS, "off"))
        .put("musicVolume", gain(musicVolume, .22f))
        .put("effectVolume", gain(effectVolume, .16f))
        .put("musicMode", choice(musicMode, MODES, "list"))
        .put("localEnabled", localEnabled)
        .put("localIndex", localIndex.coerceAtLeast(-1))
        .put("localQueue", boundedQueue(localQueue.size) { localQueue[it].toJson() })

    companion object {
        const val MAX_TRACKS = 1000
        const val MAX_QUEUE_BYTES = 256 * 1024
        private val SCORES = setOf("off", "dawn", "night", "mist")
        private val EFFECTS = setOf("off", "rain", "surf", "grove")
        private val MODES = setOf("list", "one", "shuffle")

        fun fromJson(value: JSONObject?): NativeNarrationMixSettings {
            if (value == null) return NativeNarrationMixSettings()
            val queue = value.optJSONArray("localQueue")
            val safeQueue = boundedQueue(queue?.length() ?: 0) { index ->
                NativeNarrationMixTrack.fromJson(queue?.optJSONObject(index)).toJson()
            }
            return NativeNarrationMixSettings(
                score = choice(value.opt("score"), SCORES, "off"),
                effect = choice(value.opt("effect"), EFFECTS, "off"),
                musicVolume = gain(value.opt("musicVolume"), .22f),
                effectVolume = gain(value.opt("effectVolume"), .16f),
                musicMode = choice(value.opt("musicMode"), MODES, "list"),
                localEnabled = value.opt("localEnabled") == true,
                localIndex = index(value),
                localQueue = List(safeQueue.length()) { NativeNarrationMixTrack.fromJson(safeQueue.optJSONObject(it)) },
            )
        }

        private fun choice(value: Any?, choices: Set<String>, fallback: String): String =
            (value as? String)?.takeIf { it in choices } ?: fallback

        private fun gain(value: Any?, fallback: Float): Float {
            val number = (value as? Number)?.toDouble() ?: return fallback
            return if (number.isFinite()) number.coerceIn(0.0, .6).toFloat() else fallback
        }

        private fun index(value: JSONObject): Int {
            if (!value.has("localIndex")) return 0
            val number = (value.opt("localIndex") as? Number)?.toDouble() ?: return -1
            return if (number.isFinite() && number >= 0 && number <= Int.MAX_VALUE && number % 1.0 == 0.0)
                number.toInt() else -1
        }

        // Retain a rejected entry as {} so selecting it cannot silently play a different track.
        private fun boundedQueue(count: Int, item: (Int) -> JSONObject): JSONArray {
            val length = count.coerceIn(0, MAX_TRACKS)
            val result = JSONArray()
            var bytes = 2
            repeat(length) { position ->
                val track = item(position)
                val size = track.toString().toByteArray(Charsets.UTF_8).size
                val remaining = length - position - 1
                val selected = if (bytes + size + (if (position > 0) 1 else 0) + remaining * 3 <= MAX_QUEUE_BYTES)
                    track else JSONObject()
                bytes += selected.toString().toByteArray(Charsets.UTF_8).size + if (position > 0) 1 else 0
                result.put(selected)
            }
            return result
        }
    }
}
