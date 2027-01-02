package com.fqapp.fqapp

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import org.json.JSONObject

/** Chapters always have a complete fallback. Only an approved live session
 * can atomically replace the recipes of a not-yet-played chapter. */
internal class NativeNarrationPlan(root: File, path: String) {
    val directory = File(path).canonicalFile
    @Volatile var manifest: JSONObject
        private set
    val count: Int
    private val missingBoards = mutableSetOf<Int>()
    init {
        require(directory.parentFile == root.canonicalFile && directory.isDirectory)
        val file = File(directory, "manifest.json")
        require(file.length() in 1..(2L * 1024 * 1024))
        manifest = JSONObject(file.readText())
        require(manifest.getInt("version") == 1)
        count = manifest.getInt("count")
        require(count in 1..100_000)
        require(manifest.getString("owner").matches(Regex("[a-zA-Z0-9_-]{1,100}")))
        for (index in 0 until count) {
            val chapter = File(directory, "$index.json")
            require(chapter.canonicalFile.parentFile == directory && chapter.length() in 1..(8L * 1024 * 1024))
        }
    }
    fun playbackOptions(override: JSONObject?): NativeNarrationOptions {
        val values = override ?: manifest.optJSONObject("playbackOptions")
        // Before plans carried settings, the service held a lease throughout playback.
        // Once a snapshot exists, respect its wake switch (including explicit off).
        return if (values == null) NativeNarrationOptions(wakeLock = true)
        else NativeNarrationOptions.fromJson(values)
    }

    fun chapter(index: Int): NativeNarrationQueue.Chapter {
        require(index in 0 until count)
        val data = JSONObject(File(directory, "$index.json").readText())
        if (data.optBoolean("needsStoryboard")) missingBoards.add(index)
        return decode(data)
    }

    fun needsBoard(index: Int) = index in missingBoards

    fun commitBoard(index: Int, token: Int): Boolean {
        if (!needsBoard(index)) return false
        val file = File(directory, "$index.$token.board")
        require(file.canonicalFile.parentFile == directory && file.length() in 1..(8L * 1024 * 1024))
        val previous = chapter(index)
        val data = JSONObject(file.readText())
        val replacement = decode(data)
        require(!data.optBoolean("needsStoryboard") && replacement.id == previous.id &&
            replacement.text == previous.text && replacement.title == previous.title &&
            replacement.titleEnd == previous.titleEnd && replacement.clips.isNotEmpty())
        val target = File(directory, "$index.json")
        // Publish the append-only source catalogue first. A crash between
        // renames leaves the old chapter playable. A reader which sees the
        // new clips can always resolve their scripts, including on restart.
        val staged = File(directory, "$index.$token.sources")
        if (staged.exists()) {
            require(staged.canonicalFile.parentFile == directory && staged.length() in 1..(2L * 1024 * 1024))
            val next = JSONObject(staged.readText())
            validateSources(next)
            if (!replace(staged, File(directory, "manifest.json"))) return false
            manifest = next
        }
        if (!replace(file, target)) return false
        missingBoards.remove(index)
        return true
    }

    private fun validateSources(next: JSONObject) {
        val previous = manifest
        val dynamic = setOf("httpSources", "httpSourceIds", "scriptSettings")
        val fixed = previous.keys().asSequence().toSet() - dynamic
        require(next.keys().asSequence().toSet() - dynamic == fixed)
        for (key in fixed) require(previous.get(key).toString() == next.get(key).toString() &&
            previous.get(key).javaClass == next.get(key).javaClass)
        val sources = next.getJSONObject("httpSources")
        val ids = next.getJSONArray("httpSourceIds")
        val settings = next.getJSONObject("scriptSettings")
        val previousIds = previous.getJSONArray("httpSourceIds")
        require(ids.length() > previousIds.length() && ids.length() == sources.length())
        val seen = mutableSetOf<String>()
        for (i in 0 until ids.length()) {
            val id = ids.getString(i)
            val source = sources.getJSONObject(id)
            require(seen.add(id) && source.getString("id") == id && !source.has("_localScriptConsent"))
            if (source.optString("script").isNotBlank()) require(settings.optJSONObject(id) != null)
            if (i < previousIds.length()) {
                require(id == previousIds.getString(i))
                require(previous.getJSONObject("httpSources").getJSONObject(id).toString() == source.toString())
                require(previous.getJSONObject("scriptSettings").optJSONObject(id)?.toString() ==
                    settings.optJSONObject(id)?.toString())
            }
        }
        require(settings.keys().asSequence().all { it in seen })
    }

    private fun replace(file: File, target: File): Boolean {
        // Pre-O Android uses POSIX rename. File.renameTo on Windows, unlike
        // POSIX, cannot replace an existing file. Never unlink the fallback.
        if (android.os.Build.VERSION.SDK_INT >= 26 || File.separatorChar == '\\') {
            Files.move(file.toPath(), target.toPath(),
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } else if (!file.renameTo(target)) return false
        return true
    }

    private fun decode(data: JSONObject): NativeNarrationQueue.Chapter {
        val text = data.getString("text")
        val clips = data.getJSONArray("clips")
        val titleEnd = data.optInt("titleEnd")
        require(titleEnd in 0..text.length)
        val pages = NativeNarrationOptions.parsePages(data.optJSONArray("pageRanges"), text.length)
        val pagesWithTitle = if (data.has("pageRangesWithTitle"))
            NativeNarrationOptions.parsePages(data.optJSONArray("pageRangesWithTitle"), text.length) else pages
        val pagesWithoutTitle = if (data.has("pageRangesWithoutTitle"))
            NativeNarrationOptions.parsePages(data.optJSONArray("pageRangesWithoutTitle"), text.length) else pages
        fun boundary(offset: Int): Boolean = offset == 0 || offset == text.length || !Character.isLowSurrogate(text[offset])
        require(boundary(titleEnd) && (pages + pagesWithTitle + pagesWithoutTitle).all {
            boundary(it.first) && boundary(it.last + 1)
        })
        var previous = 0
        return NativeNarrationQueue.Chapter(data.getString("id"), data.getString("title"), text,
            (0 until clips.length()).map { i ->
                val clip = clips.getJSONObject(i)
                val start = clip.getInt("start"); val end = clip.getInt("end")
                require(start >= previous && end > start && end <= text.length)
                previous = end
                val key = clip.getString("key")
                require(key.matches(Regex("[a-f0-9]{64}")))
                val recipe = clip.getJSONObject("recipe")
                require(recipe.getString("kind") in setOf("system", "http"))
                NativeNarrationQueue.Clip(key, start, end, recipe.toString())
            }, titleEnd, pages, pagesWithTitle, pagesWithoutTitle)
    }
}
