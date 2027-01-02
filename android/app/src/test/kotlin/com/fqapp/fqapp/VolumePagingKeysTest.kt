package com.fqapp.fqapp

import android.view.KeyEvent.*
import org.junit.Assert.*
import org.junit.Test

class VolumePagingKeysTest {
    private val pages = mutableListOf<Int>()
    private var playing = false
    private val keys = VolumePagingKeys({ playing }) { pages.add(it) }
    private val options = mapOf("enabled" to true, "preferMedia" to true,
        "previousKeys" to listOf(92), "nextKeys" to listOf(93))

    @Test fun mediaKeepsItsPressAndDedicatedKeysStillWork() {
        keys.configure(options)
        playing = true
        assertFalse(keys.dispatch(KEYCODE_VOLUME_UP, ACTION_DOWN, 0))
        assertTrue(keys.dispatch(93, ACTION_DOWN, 0))
        assertTrue(keys.dispatch(93, ACTION_UP, 0))
        playing = false
        assertFalse(keys.dispatch(KEYCODE_VOLUME_UP, ACTION_DOWN, 1))
        assertFalse(keys.dispatch(KEYCODE_VOLUME_UP, ACTION_UP, 0))
        assertEquals(listOf(1), pages)
    }

    @Test fun repeatsStopAtRouteChange() {
        keys.configure(options + ("longPress" to true))
        assertTrue(keys.dispatch(KEYCODE_VOLUME_UP, ACTION_DOWN, 0))
        assertTrue(keys.dispatch(KEYCODE_VOLUME_UP, ACTION_DOWN, 1))
        keys.configure(false)
        keys.configure(options + ("longPress" to true))
        assertTrue(keys.dispatch(KEYCODE_VOLUME_UP, ACTION_DOWN, 2))
        assertTrue(keys.dispatch(KEYCODE_VOLUME_UP, ACTION_UP, 0))
        assertEquals(listOf(-1, -1), pages)
    }

    @Test fun readerAndDisabledBehavior() {
        assertFalse(keys.dispatch(KEYCODE_VOLUME_DOWN, ACTION_DOWN, 0))
        playing = true
        keys.configure(options + ("preferMedia" to false))
        assertTrue(keys.dispatch(KEYCODE_VOLUME_DOWN, ACTION_DOWN, 0))
        assertTrue(keys.dispatch(KEYCODE_VOLUME_DOWN, ACTION_DOWN, 1))
        keys.configure(options + ("volumeKeys" to false))
        assertTrue(keys.dispatch(KEYCODE_VOLUME_DOWN, ACTION_UP, 0))
        assertFalse(keys.dispatch(KEYCODE_VOLUME_DOWN, ACTION_DOWN, 0))
        assertTrue(keys.dispatch(92, ACTION_DOWN, 0))
        assertEquals(listOf(1, -1), pages)
    }
}
