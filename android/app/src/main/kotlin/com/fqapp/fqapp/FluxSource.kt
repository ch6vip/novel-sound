package com.fqapp.fqapp

/** Match pages in reading order. SDK offsets cannot index the app's text:
 * synthetic headings, line breaks, whitespace and media markers differ. */
internal class FluxSource(text: String, pages: List<String>) {
    val length = text.length
    private val starts: List<Int>

    init {
        require(pages.isNotEmpty())
        val offsets = IntArray(length)
        val compact = buildString {
            for ((i, c) in text.withIndex()) if (visible(c)) {
                offsets[this.length] = i
                append(c)
            }
        }
        var cursor = 0
        starts = pages.mapIndexed { index, page ->
            val needle = page.filter(::visible)
            if (needle.isEmpty()) {
                require(pages.size == 1 && compact.isEmpty()) { "无法定位插图页" }
                0
            } else {
                val start = if (index == 0) compact.indexOf(needle) else cursor
                require(start >= 0 && compact.startsWith(needle, start)) { "原书正文与导入文本不匹配" }
                cursor = start + needle.length
                if (index == 0) 0 else offsets[start]
            }
        }
        require(cursor == compact.length) { "原书正文不完整" }
    }

    private fun visible(c: Char) = !c.isWhitespace() && c != '\uFFFC'
    fun start(index: Int) = starts[index]
    fun end(index: Int) = starts.getOrNull(index + 1) ?: length
    val count get() = starts.size
    fun page(offset: Int): Int {
        if (offset < 0) return starts.lastIndex
        val index = starts.binarySearch(offset)
        return if (index >= 0) index else -index - 2
    }
}
