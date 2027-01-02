package com.fqapp.fqapp

import org.json.JSONObject

/** A service-owned snapshot survives detaching the Flutter engine. */
internal data class NativeNarrationOptions(
    val cacheBytes: Long = DEFAULT_CACHE_BYTES,
    val ignoreAudioFocus: Boolean = false,
    val pauseOnCall: Boolean = false,
    val wakeLock: Boolean = false,
    val mediaButtonParagraph: Boolean = false,
    val thoughtEnabled: Boolean = true,
    val readByPage: Boolean = false,
    val skipChapterTitle: Boolean = false,
    val pageChapterId: String? = null,
    val pageRanges: List<IntRange> = emptyList(),
    val concurrency: Int = 2,
    val mix: NativeNarrationMixSettings = NativeNarrationMixSettings(),
) {
    fun toJson(): JSONObject = JSONObject()
        .put("cacheBytes", cacheBytes)
        .put("ignoreAudioFocus", ignoreAudioFocus)
        .put("pauseOnCall", pauseOnCall)
        .put("wakeLock", wakeLock)
        .put("mediaButtonParagraph", mediaButtonParagraph)
        .put("thoughtEnabled", thoughtEnabled)
        .put("readByPage", readByPage)
        .put("skipChapterTitle", skipChapterTitle)
        .put("pageChapterId", pageChapterId)
        .put("pageRanges", org.json.JSONArray().apply {
            pageRanges.forEach { put(JSONObject().put("start", it.first).put("end", it.last + 1)) }
        })
        .put("concurrency", concurrency)
        .put("mix", mix.toJson())

    companion object {
        private const val GIB = 1024L * 1024 * 1024
        const val DEFAULT_CACHE_BYTES = 5L * GIB

        fun fromJson(value: JSONObject?): NativeNarrationOptions = NativeNarrationOptions(
            cacheBytes = (value?.optLong("cacheBytes", DEFAULT_CACHE_BYTES) ?: DEFAULT_CACHE_BYTES)
                .coerceIn(GIB, 1024L * GIB),
            ignoreAudioFocus = value?.optBoolean("ignoreAudioFocus") == true,
            pauseOnCall = value?.optBoolean("pauseOnCall") == true,
            wakeLock = value?.optBoolean("wakeLock") == true,
            mediaButtonParagraph = value?.optBoolean("mediaButtonParagraph") == true,
            thoughtEnabled = value?.optBoolean("thoughtEnabled", true) != false,
            readByPage = value?.optBoolean("readByPage") == true,
            skipChapterTitle = value?.optBoolean("skipChapterTitle") == true,
            pageChapterId = value?.optString("pageChapterId")?.takeIf { it.isNotEmpty() },
            pageRanges = parsePages(value?.optJSONArray("pageRanges")),
            concurrency = (value?.optInt("concurrency", 2) ?: 2).coerceIn(1, 16),
            mix = NativeNarrationMixSettings.fromJson(value?.optJSONObject("mix")),
        )
        fun parsePages(value: org.json.JSONArray?, textLength: Int = Int.MAX_VALUE): List<IntRange> {
            if (value == null) return emptyList()
            require(value.length() <= 100_000) { "分页数量过多" }
            var previous = 0
            return (0 until value.length()).map { index ->
                val page = value.getJSONObject(index)
                val start = page.getInt("start"); val end = page.getInt("end")
                require(start >= previous && end > start && end <= textLength) { "分页坐标无效" }
                previous = end
                start until end
            }
        }
    }
}

/** Multiple interruptions may overlap. A manual pause cancels every pending resume. */
internal class NativeNarrationInterruptions {
    private val reasons = mutableSetOf<String>()
    private var resumeRequested = false
    val blocked get() = reasons.isNotEmpty()

    fun pause(reason: String, playing: Boolean) {
        reasons.add(reason)
        resumeRequested = resumeRequested || playing
    }

    fun resume(reason: String): Boolean {
        if (!reasons.remove(reason) || blocked || !resumeRequested) return false
        resumeRequested = false
        return true
    }

    fun manualPause() {
        resumeRequested = false
        // The focus listener is abandoned by a manual pause and cannot clear this later.
        reasons.remove("focus")
    }

    fun clear() { reasons.clear(); resumeRequested = false }
}
