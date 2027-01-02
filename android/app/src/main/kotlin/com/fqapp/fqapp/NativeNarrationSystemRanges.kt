package com.fqapp.fqapp

/** Optional engine frame anchors. Multi-character ranges retain their real
 * starts and estimate internal character times between successive anchors. */
internal class NativeNarrationSystemRanges(private val text: String) {
    private data class Range(val first: Int, val end: Int, val frame: Int)
    private val offsets = NativeNarrationSpeechMarks.spokenOffsets(text)
    private val ranges = ArrayList<Range>()
    private var rate = 0
    private var invalid = false
    @Synchronized fun hasCompleteRanges() = !invalid && ranges.isNotEmpty() && ranges.last().end == offsets.size

    @Synchronized fun begin(sampleRate: Int) {
        if (sampleRate !in 8_000..192_000 || rate != 0 && rate != sampleRate) invalid = true
        else rate = sampleRate
    }

    @Synchronized fun accept(start: Int, end: Int, frame: Int) {
        if (invalid) return
        if (rate == 0 || start < 0 || end <= start || end > text.length || frame < 0 ||
            start > 0 && Character.isLowSurrogate(text[start]) ||
            end < text.length && Character.isLowSurrogate(text[end]) ||
            offsets.size !in 1..NativeNarrationSpeechMarks.MAX_MARKS) { invalid = true; return }
        fun index(offset: Int) = offsets.binarySearch(offset).let { if (it < 0) -it - 1 else it }
        val first = index(start)
        val last = index(end)
        if (first == last) return
        val previous = ranges.lastOrNull()
        if (first != (previous?.end ?: 0) || previous != null && frame <= previous.frame ||
            frame.toLong() * 1000 / rate > NativeNarrationSpeechMarks.MAX_TIME) { invalid = true; return }
        ranges.add(Range(first, last, frame))
    }

    @Synchronized fun complete(durationMs: Long = 0, speech: NativeNarrationSpeechWindow? = null): IntArray? {
        if (invalid || rate == 0 || ranges.isEmpty() || ranges.last().end != offsets.size) return null
        val starts = IntArray(offsets.size)
        val silences = if (durationMs > 0 && speech != null && speech.durationMs > 0) {
            speech.pauses.sortedBy { it.startMs }.map {
                it.startMs.toLong() * durationMs / speech.durationMs to
                    it.endMs.toLong() * durationMs / speech.durationMs
            }
        } else emptyList()
        var firstPause = 0
        ranges.forEachIndexed { index, range ->
            val start = range.frame.toLong() * 1000 / rate
            val count = range.end - range.first
            val end = ranges.getOrNull(index + 1)?.let { it.frame.toLong() * 1000 / rate }
                ?: if (durationMs > 0 && speech != null && speech.durationMs > 0)
                    speech.lastMs.toLong() * durationMs / speech.durationMs else durationMs
            val pauses = ArrayList<Pair<Long, Long>>()
            if (count > 1) {
                while (firstPause < silences.size && silences[firstPause].second <= start) firstPause++
                for (p in firstPause until silences.size) {
                    if (silences[p].first >= end) break
                    val from = silences[p].first.coerceAtLeast(start)
                    val until = silences[p].second.coerceAtMost(end)
                    if (until > from) {
                        val previous = pauses.lastOrNull()
                        if (previous != null && from <= previous.second) {
                            pauses[pauses.lastIndex] = previous.first to maxOf(previous.second, until)
                        } else pauses.add(from to until)
                    }
                }
            }
            val voiced = end - start - pauses.sumOf { it.second - it.first }
            if (count > 1 && (end <= start || voiced < count)) return null
            var pauseIndex = 0
            var shift = 0L
            for (i in 0 until count) {
                var time = start + voiced * i / count + shift
                while (i > 0 && pauseIndex < pauses.size && time >= pauses[pauseIndex].first) {
                    val (from, to) = pauses[pauseIndex++]
                    time += to - from
                    shift += to - from
                }
                if (time !in 0..NativeNarrationSpeechMarks.MAX_TIME.toLong() ||
                    durationMs > 0 && time >= durationMs) return null
                starts[range.first + i] = time.toInt()
            }
        }
        return starts.takeIf { (1 until it.size).all { i -> it[i] > it[i - 1] } }
    }
}
