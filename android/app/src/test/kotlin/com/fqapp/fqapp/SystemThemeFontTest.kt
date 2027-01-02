package com.fqapp.fqapp

import java.nio.ByteBuffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SystemThemeFontTest {
    @Test fun copyPreservesNativeBufferPosition() {
        val data = ByteArray(16) { it.toByte() }
        val buffer = ByteBuffer.wrap(data).asReadOnlyBuffer()
        buffer.position(5)
        assertArrayEquals(data, nextFontChunk(openThemeFont(buffer, 0)!!))
        assertEquals(5, buffer.position())
    }

    @Test fun chunksAreBoundedAndKeepTheirOrder() {
        val data = ByteArray(THEME_FONT_CHUNK_BYTES + 17) { it.toByte() }
        val source = openThemeFont(ByteBuffer.wrap(data), 0)!!
        val first = nextFontChunk(source)!!
        val last = nextFontChunk(source)!!
        assertEquals(THEME_FONT_CHUNK_BYTES, first.size)
        assertEquals(17, last.size)
        assertArrayEquals(data, first + last)
        assertNull(nextFontChunk(source))
    }

    @Test fun largestAcceptedMappingNeverNeedsAFullChannelMessage() {
        val buffer = ByteBuffer.allocateDirect(MAX_THEME_FONT_BYTES)
        val source = openThemeFont(buffer, 0)!!
        var total = 0
        while (source.hasRemaining()) {
            val chunk = nextFontChunk(source)!!
            assertEquals(THEME_FONT_CHUNK_BYTES, chunk.size)
            total += chunk.size
        }
        assertEquals(MAX_THEME_FONT_BYTES, total)
    }

    @Test fun unsupportedFaceAndInvalidSizesFallBack() {
        assertNull(openThemeFont(ByteBuffer.allocate(16), 1))
        assertNull(openThemeFont(ByteBuffer.allocate(11), 0))
        assertNull(openThemeFont(ByteBuffer.allocate(MAX_THEME_FONT_BYTES + 1), 0))
    }
}
