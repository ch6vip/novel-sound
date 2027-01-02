package com.fqapp.fqapp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class FluxSourceTest {
    @Test fun preservesTitleSeparatorsAndUtf16() {
        val source = FluxSource("标题\n甲😀\n乙\uFFFC丙")
        assertEquals(3..9, source.locate("甲😀 乙丙", 0))
        assertEquals(7..9, source.locate("乙丙", 0))
    }

    @Test fun rejectsAmbiguousOrUnmatchedText() {
        val source = FluxSource("甲乙甲乙")
        assertEquals(2..3, source.locate("甲乙", 2))
        assertThrows(IllegalArgumentException::class.java) { source.locate("甲乙", 1) }
        assertThrows(IllegalArgumentException::class.java) { source.locate("丁", 0) }
        assertThrows(IllegalArgumentException::class.java) { source.locate("", 0) }
    }
}
