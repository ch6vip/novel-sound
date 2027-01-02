package com.fqapp.fqapp.readaloud

/** Policy belongs to the active narration owner. Recording playback keeps its
 * existing foreground-service protection and audio-focus behavior. */
internal object ReadAloudPlaybackPolicy {
    var owner: String? = null
        private set
    var ignoreAudioFocus = false
        private set
    var wakeLock = false
        private set

    fun update(owner: String, ignoreAudioFocus: Boolean, wakeLock: Boolean) {
        require(owner.isNotBlank())
        this.owner = owner
        this.ignoreAudioFocus = ignoreAudioFocus
        this.wakeLock = wakeLock
    }

    fun shouldHoldWake(mediaOwner: String?) = owner != mediaOwner || wakeLock

    fun clear(expectedOwner: String) {
        if (owner != expectedOwner) return
        owner = null
        ignoreAudioFocus = false
        wakeLock = false
    }
}
