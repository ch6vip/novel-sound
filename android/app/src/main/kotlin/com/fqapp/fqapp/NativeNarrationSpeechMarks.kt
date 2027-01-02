package com.fqapp.fqapp

// Adapted from Legado NG 18f1160b TtsSpeechMarks/ReadAloudSpeechTiming.
// SPDX-License-Identifier: GPL-3.0-or-later
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.security.MessageDigest
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

internal class NativeNarrationSpeechMarks(private val text: String,
    private val onChanged: ((IntArray?) -> Unit)? = null) {
    private val offsets = spokenOffsets(text)
    private val starts = ArrayList<Int>()
    private var invalid = false
    private var delivered: IntArray? = null
    fun reset() { starts.clear(); invalid = false; notifyChanged() }

    fun accept(value: Any?) {
        if (value !is JSONObject || invalid || offsets.size !in 1..MAX_MARKS) return
        try {
            if (read(value)) return
            for (key in listOf("data", "result", "metadata")) {
                val child = value.optJSONObject(key)
                if (child != null && read(child)) return
            }
        } catch (_: RuntimeException) { invalid = true }
        finally { notifyChanged() }
    }

    fun complete(): IntArray? = starts.takeIf { !invalid && it.isNotEmpty() && it.size == offsets.size }?.toIntArray()

    private fun notifyChanged() {
        val ready = complete()
        if (ready == null && delivered == null || ready != null && delivered?.contentEquals(ready) == true) return
        delivered = ready
        onChanged?.invoke(ready?.copyOf())
    }

    private fun read(root: JSONObject): Boolean {
        val alignment = root.optJSONObject("alignment") ?: root
        val chars = alignment.opt("characters") ?: alignment.opt("chars")
        val seconds = alignment.opt("character_start_times_seconds")
        val times = seconds ?: alignment.opt("charStartTimesMs")
        if (chars != null && times != null) {
            require(chars is JSONArray && times is JSONArray && chars.length() == times.length() && chars.length() <= MAX_MARKS)
            for (i in 0 until chars.length()) {
                val label = chars.getString(i)
                require(label.length <= 2 && label.codePointCount(0, label.length) == 1)
                add(label, times.getDouble(i) * if (seconds == null) 1 else 1000, null)
            }
            return true
        }
        val words = root.opt("words") ?: root.opt("word_timestamps") ?: root.opt("timestamps")
        if (words !is JSONArray) return false
        require(words.length() <= MAX_MARKS)
        for (i in 0 until words.length()) {
            val word = words.getJSONObject(i)
            val label = word.opt("word") ?: word.get("text")
            val milliseconds = word.opt("start_ms") ?: word.opt("startTimeMs")
            val end = if (milliseconds == null) word.opt("end") else word.opt("end_ms") ?: word.opt("endTimeMs")
            val scale = if (milliseconds == null) 1000.0 else 1.0
            add(label.toString(), (milliseconds ?: word.get("start")).toString().toDouble() * scale,
                end?.takeUnless { it == JSONObject.NULL }?.toString()?.toDouble()?.times(scale))
        }
        return true
    }

    private fun add(label: String, start: Double, end: Double?) {
        require(label.length <= 4096 && start.isFinite() && start in 0.0..MAX_TIME.toDouble())
        require(end == null || end.isFinite() && end in start..MAX_TIME.toDouble())
        val units = spokenOffsets(label)
        if (units.isEmpty()) return
        val step = if (units.size == 1) 0.0 else {
            require(end != null && end > start)
            (end - start) / units.size
        }
        units.forEachIndexed { index, offset ->
            require(starts.size < offsets.size && label.codePointAt(offset) == text.codePointAt(offsets[starts.size]))
            val time = (start + index * step).roundToInt()
            require(starts.isEmpty() || time > starts.last())
            starts.add(time)
        }
    }

    companion object {
        const val MAX_MARKS = 32768
        const val MAX_TIME = 3600000
        fun spokenOffsets(text: String): IntArray {
            val offsets = ArrayList<Int>()
            var i = 0
            while (i < text.length) {
                val code = text.codePointAt(i)
                if (Character.isLetterOrDigit(code)) offsets.add(i)
                i += Character.charCount(code)
            }
            return offsets.toIntArray()
        }
        fun sidecar(audio: File) = File(audio.path + ".timing")
        private fun contentKey(audio: File): ByteArray {
            val digest = MessageDigest.getInstance("SHA-256")
            audio.inputStream().buffered().use { input ->
                val buffer = ByteArray(8192)
                while (true) { val count = input.read(buffer); if (count < 0) break; digest.update(buffer, 0, count) }
            }
            return digest.digest()
        }
        fun publish(audio: File, starts: IntArray?) {
            val target = sidecar(audio)
            var part: File? = null
            try {
                target.delete()
                if (starts == null) return
                part = File.createTempFile(audio.name, ".part", audio.parentFile)
                DataOutputStream(part.outputStream().buffered()).use { output ->
                    output.writeInt(1)
                    output.write(contentKey(audio))
                    output.writeInt(starts.size)
                    starts.forEach(output::writeInt)
                }
                part.renameTo(target)
            } catch (_: java.io.IOException) { /* Optional timing cannot fail audio publication. */ }
            finally { part?.delete() }
        }
        fun read(audio: File): IntArray? { return try {
            val file = sidecar(audio)
            if (!file.isFile || file.length() !in 44..(44L + MAX_MARKS * 4)) null
            else DataInputStream(file.inputStream().buffered()).use { input ->
                if (input.readInt() != 1) return null
                val digest = ByteArray(32).also(input::readFully)
                if (!digest.contentEquals(contentKey(audio))) return null
                val count = input.readInt()
                if (count !in 1..MAX_MARKS || file.length() != 40L + count * 4L) return null
                IntArray(count) { input.readInt() }.takeIf { starts ->
                    starts.first() >= 0 && starts.last() <= MAX_TIME &&
                        (1 until starts.size).all { starts[it] > starts[it - 1] }
                }
            }
        } catch (_: java.io.IOException) { null } }
    }
}

internal class NativeNarrationSpeechTiming private constructor(private val offsets: IntArray, private val starts: IntArray,
    private val measuredDuration: Long = 0, private val mediaDuration: Long = 0,
    private val pagePauses: List<Pair<Long, Long>> = emptyList()) {
    fun offset(positionMs: Long): Int {
        val time = if (measuredDuration > 0 && mediaDuration > 0) positionMs.coerceIn(0, mediaDuration) * measuredDuration / mediaDuration else positionMs
        val found = starts.binarySearch(time.coerceIn(0, Int.MAX_VALUE.toLong()).toInt())
        return offsets.getOrNull(if (found >= 0) found else -found - 2) ?: -1
    }
    fun positionMs(offset: Int): Long {
        val found = offsets.binarySearch(offset)
        val time = starts[if (found >= 0) found else (-found - 1).coerceAtMost(starts.lastIndex)].toLong()
        return if (measuredDuration > 0 && mediaDuration > 0) (time * mediaDuration + measuredDuration - 1) / measuredDuration else time
    }
    /** Stop in the last measured silence before the next page's first voice. */
    fun pagePositionMs(offset: Int): Long {
        val found = offsets.binarySearch(offset)
        val next = if (found >= 0) found else (-found - 1).coerceAtMost(offsets.lastIndex)
        val target = positionMs(offset)
        if (next == 0) return target
        val previous = positionMs(offsets[next - 1])
        // Energy windows use 10 ms frames and trim 20 ms from a pause's end.
        // A distant internal silence cannot identify this page boundary.
        return pagePauses.lastOrNull { (start, end) -> start > previous && target - end in 0L..50L }?.first ?: target
    }
    companion object {
        /** Duration-only fallback. Punctuation, whitespace and surrogate pairs
         * do not consume the same time as additional spoken characters. */
        fun estimatePagePositionMs(text: String, offset: Int, durationMs: Long): Long {
            if (durationMs <= 0) return 0
            val offsets = NativeNarrationSpeechMarks.spokenOffsets(text)
            if (offsets.isEmpty()) return 0
            val found = offsets.binarySearch(offset.coerceIn(0, text.length))
            val count = if (found >= 0) found else -found - 1
            return durationMs * count / offsets.size
        }
        fun create(text: String, starts: IntArray?, durationMs: Long, speech: NativeNarrationSpeechWindow? = null): NativeNarrationSpeechTiming? {
            val offsets = NativeNarrationSpeechMarks.spokenOffsets(text)
            if (offsets.isEmpty()) return null
            val pauses = if (durationMs > 0 && speech != null && speech.durationMs > 0) speech.pauses.map { pause ->
                fun scale(time: Int) = (time.toLong() * durationMs + speech.durationMs - 1) / speech.durationMs
                scale(pause.startMs) to scale(pause.endMs)
            } else emptyList()
            if (starts != null && starts.size == offsets.size && starts.first() >= 0 &&
                starts.last() <= NativeNarrationSpeechMarks.MAX_TIME && (durationMs <= 0 || starts.last() < durationMs) &&
                (1 until starts.size).all { starts[it] > starts[it - 1] }) return NativeNarrationSpeechTiming(offsets, starts.copyOf(), pagePauses = pauses)
            // Provider marks already use absolute media time. PCM alignment
            // still needs the decoder's final duration before it can rescale.
            if (durationMs <= 0 || speech == null || speech.durationMs < offsets.size) return null
            val aligned = speech.align(text, offsets) ?: return null
            return NativeNarrationSpeechTiming(offsets, aligned, speech.durationMs.toLong(), durationMs, pauses)
        }
    }
}
