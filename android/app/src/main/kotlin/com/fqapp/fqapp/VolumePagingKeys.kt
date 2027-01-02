package com.fqapp.fqapp

import android.view.KeyEvent

/** Keep a key press with its original recipient until key-up, even across route changes. */
internal class VolumePagingKeys(
    private val mediaActive: () -> Boolean,
    private val page: (Int) -> Unit,
) {
    private val held = mutableMapOf<Int, Int>()
    private var enabled = false
    private var volume = false
    private var repeat = false
    private var preferMedia = false
    private var previous = emptySet<Int>()
    private var next = emptySet<Int>()

    fun configure(arguments: Any?) {
        cancelRepeats()
        val options = arguments as? Map<*, *>
        enabled = if (options == null) arguments == true else options["enabled"] == true
        volume = options?.get("volumeKeys") != false
        repeat = options?.get("longPress") == true
        preferMedia = options?.get("preferMedia") == true
        previous = (options?.get("previousKeys") as? List<*>)?.filterIsInstance<Int>()?.toSet().orEmpty()
        next = (options?.get("nextKeys") as? List<*>)?.filterIsInstance<Int>()?.toSet().orEmpty()
    }

    fun cancelRepeats() {
        for (key in held.keys) held[key] = 0
    }

    fun dispatch(key: Int, action: Int, repeatCount: Int): Boolean {
        if (action == KeyEvent.ACTION_UP) return held.remove(key) != null
        if (action != KeyEvent.ACTION_DOWN) return false
        if (repeatCount > 0) {
            val direction = held[key] ?: return false
            if (repeat && direction != 0) page(direction)
            return true
        }
        held.remove(key)
        if (!enabled) return false
        val direction = when {
            key in previous -> -1
            key in next -> 1
            volume && key == KeyEvent.KEYCODE_VOLUME_UP -> -1
            volume && key == KeyEvent.KEYCODE_VOLUME_DOWN -> 1
            else -> return false
        }
        if (preferMedia && (key == KeyEvent.KEYCODE_VOLUME_UP || key == KeyEvent.KEYCODE_VOLUME_DOWN)
            && mediaActive()) return false
        held[key] = direction
        page(direction)
        return true
    }
}
