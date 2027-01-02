package com.fqapp.fqapp

/** Keep Flutter's UTF-16 offsets, including the synthetic heading and paragraph separators. */
internal class FluxSource(val text: String) {
    private val offsets = IntArray(text.length)
    private val compact = buildString {
        for ((i, c) in text.withIndex()) if (!c.isWhitespace() && c != '\uFFFC') {
            offsets[length] = i
            append(c)
        }
    }

    fun locate(page: String, hint: Int): IntRange {
        val needle = page.filterNot { it.isWhitespace() || it == '\uFFFC' }
        if (needle.isEmpty()) {
            require(compact.isEmpty()) { "无法定位插图页" }
            return 0 until text.length
        }
        val start = compact.indexOf(needle)
        require(start >= 0) { "原书正文与导入文本不匹配" }
        // Repeated passages have no unique source location. Only accept an exact
        // match at the SDK offset, otherwise let WebView use the DOM projection.
        val index = if (compact.indexOf(needle, start + 1) < 0) start else {
            require(compact.startsWith(needle, hint)) { "无法唯一定位正文" }
            hint
        }
        return offsets[index]..offsets[index + needle.lastIndex]
    }
}
