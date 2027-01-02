package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class FluxSourceTest {
    @Test fun preservesHeadingSeparatorsAndUtf16() {
        val source = FluxSource("标题\n甲😀\n乙\uFFFC丙", listOf("甲😀", "乙 丙"))
        assertEquals(0, source.start(0))
        assertEquals(7, source.end(0))
        assertEquals(7, source.start(1))
        assertEquals(10, source.end(1))
        assertEquals(0, source.page(6))
        assertEquals(1, source.page(7))
        assertEquals(1, source.page(-1))
    }

    @Test fun repeatedTextUsesReadingOrder() {
        val source = FluxSource("章名\n甲乙\n 甲乙\n甲乙", listOf("甲乙", "甲乙", "甲乙"))
        assertEquals(7, source.start(1))
        assertEquals(10, source.start(2))
        assertEquals(2, source.page(11))
    }

    @Test fun rejectsUnmatchedOrTruncatedText() {
        assertThrows(IllegalArgumentException::class.java) { FluxSource("甲乙", listOf("丁")) }
        assertThrows(IllegalArgumentException::class.java) { FluxSource("甲乙", listOf("甲")) }
        assertThrows(IllegalArgumentException::class.java) { FluxSource("甲乙", listOf("")) }
    }
}
