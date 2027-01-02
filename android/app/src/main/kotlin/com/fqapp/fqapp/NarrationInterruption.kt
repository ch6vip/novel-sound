package com.fqapp.fqapp

/** Policy is fixed for one focus lease; duck must not undo an earlier transient loss. */
internal class NarrationInterruption(private val pauseWhenDucked: Boolean) {
    enum class Action { NONE, PAUSE, RESUME, STOP }
    private var paused = false
    private var stopped = false

    fun change(change: Int): Action {
        if (stopped) return Action.NONE
        return when (change) {
            -1 -> {
                stopped = true
                paused = false
                Action.STOP
            }
            -2, -3 -> {
                if ((change == -2 || pauseWhenDucked) && !paused) {
                    paused = true
                    Action.PAUSE
                } else Action.NONE
            }
            1 -> if (paused) {
                paused = false
                Action.RESUME
            } else Action.NONE
            else -> Action.NONE
        }
    }
}
