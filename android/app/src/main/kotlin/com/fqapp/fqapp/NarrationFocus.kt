package com.fqapp.fqapp

/** One focus lease per narration session, independent of its clip decoders. */
internal class NarrationFocus(
    private val request: (Boolean, (Int) -> Unit) -> Boolean,
    private val abandon: () -> Unit,
    private val notify: (String, String) -> Unit,
    private val pauseWhenDucked: () -> Boolean = { false }
) {
    var owner: String? = null
        private set
    private var epoch = 0
    private var granted = false
    private var interrupted = false

    fun canPlay(id: String) = owner == id && granted

    fun acquire(id: String): Boolean {
        if (canPlay(id)) return true
        clear()
        owner = id
        val current = epoch
        val accepted = try {
            val pauseForDuck = pauseWhenDucked()
            val interruption = NarrationInterruption(pauseForDuck)
            request(pauseForDuck) { change ->
                if (epoch == current && owner == id) {
                    when (interruption.change(change)) {
                        NarrationInterruption.Action.RESUME -> {
                            interrupted = false
                            granted = true
                            notify(id, "interruptionResume")
                        }
                        NarrationInterruption.Action.STOP -> {
                            clear()
                            notify(id, "interruptionStop")
                        }
                        NarrationInterruption.Action.PAUSE -> {
                            granted = false
                            interrupted = true
                            notify(id, "interruptionPause")
                        }
                        NarrationInterruption.Action.NONE -> Unit
                    }
                }
            }
        } catch (error: RuntimeException) {
            clear()
            throw error
        }
        if (epoch != current || owner != id) return false
        granted = accepted && !interrupted
        if (!accepted) clear()
        return granted
    }

    fun release(id: String) {
        if (owner == id) clear()
    }

    fun noisy() {
        val id = owner ?: return
        clear()
        notify(id, "interruptionStop")
    }

    fun clear() {
        ++epoch
        owner = null
        granted = false
        interrupted = false
        abandon()
    }
}
