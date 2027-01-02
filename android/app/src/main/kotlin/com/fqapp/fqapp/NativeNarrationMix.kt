package com.fqapp.fqapp

import android.content.Context
import kotlin.random.Random

/** Auxiliary players belong to the independent service and share its speech focus. */
internal class NativeNarrationMix(
    createLayer: (Set<String>, () -> Unit, ((String) -> Unit)?) -> Layer,
    private val randomIndex: (Int) -> Int = { Random.nextInt(it) },
    private val onIndexChanged: (Int) -> Unit = {},
) : AutoCloseable {
    internal interface Layer {
        fun builtIn(key: String, volume: Float)
        fun local(track: NativeNarrationMixTrack, volume: Float, repeat: Boolean)
        fun hold()
        fun reset()
        val playing: Boolean
    }

    constructor(context: Context, onIndexChanged: (Int) -> Unit = {}) : this(
        { allowed, failure, completed ->
            NativeNarrationMixLayer(context, allowed, failure, completed)
        }, onIndexChanged = onIndexChanged,
    )

    private val music = createLayer(setOf("dawn", "night", "mist"), ::musicFailed, ::completed)
    private val effect = createLayer(setOf("rain", "surf", "grove"), ::effectFailed, null)
    private var requested = NativeNarrationMixSettings()
    private var index = requested.localIndex
    private var audible = false
    private var fade = 1f
    private var closed = false
    private var musicError = false
    private var effectError = false
    private var validatedTrackId: String? = null
    private data class Applied(
        val settings: NativeNarrationMixSettings, val index: Int, val audible: Boolean,
        val fade: Float, val musicError: Boolean, val effectError: Boolean,
    )
    private var applied: Applied? = null

    val settings: NativeNarrationMixSettings get() = requested.copy(localIndex = index)

    /** A volume/policy update must not restart a queue that has already advanced. */
    fun configure(next: NativeNarrationMixSettings): NativeNarrationMixSettings {
        if (closed) return settings
        val selectionChanged = next.localQueue != requested.localQueue ||
            next.localEnabled != requested.localEnabled ||
            next.localIndex != requested.localIndex && next.localIndex != index
        if (selectionChanged) {
            index = next.localIndex
            validatedTrackId = null
            safely { music.reset() }
        }
        // Explicit reapplication is also the existing UI's retry operation.
        musicError = false
        effectError = false
        applied = null
        requested = next
        apply()
        return settings
    }

    /** Only a decoder's actual isPlaying state can authorize the layers. */
    fun updatePlayback(speechPlaying: Boolean, sleepRemainingMs: Long? = null) {
        if (closed) return
        audible = speechPlaying
        fade = sleepRemainingMs?.let { (it / 30_000f).coerceIn(0f, 1f) } ?: 1f
        apply()
    }

    fun hold() {
        if (closed) return
        audible = false
        apply()
    }

    private fun apply() {
        if (closed) return
        val state = Applied(requested, index, audible, fade, musicError, effectError)
        if (applied == state) return
        applied = state
        val local = requested.localQueue.getOrNull(index)
        val unavailable = requested.localEnabled &&
            (local == null || local.id.isEmpty() || local.path.isEmpty())
        if (unavailable) {
            validatedTrackId = null
            musicError = true
            safely { music.reset() }
        }
        if (!audible) {
            safely { music.hold() }
            safely { effect.hold() }
            rememberApplied()
            return
        }
        if (!musicError) {
            try {
                if (requested.localEnabled) {
                    // getOrNull deliberately preserves unsupported/online queue positions.
                    if (local != null) {
                        music.local(local, requested.musicVolume * fade, requested.musicMode == "one")
                        validatedTrackId = local.id
                    }
                } else if (requested.score in setOf("dawn", "night", "mist")) {
                    music.builtIn(requested.score, requested.musicVolume * fade)
                } else music.reset()
            } catch (_: Exception) { musicFailed() }
        }
        if (!effectError) {
            try {
                if (requested.effect in setOf("rain", "surf", "grove")) {
                    effect.builtIn(requested.effect, requested.effectVolume * fade)
                } else effect.reset()
            } catch (_: Exception) { effectFailed() }
        }
        rememberApplied()
    }

    private fun rememberApplied() {
        applied = Applied(requested, index, audible, fade, musicError, effectError)
    }

    private fun completed(trackId: String) {
        if (closed || !audible || musicError || !requested.localEnabled ||
            requested.localQueue.getOrNull(index)?.id != trackId) return
        val size = requested.localQueue.size
        if (size == 0) return
        index = when (requested.musicMode) {
            "one" -> index
            "shuffle" -> if (size == 1) 0 else {
                val choice = randomIndex(size - 1).coerceIn(0, size - 2)
                if (choice >= index) choice + 1 else choice
            }
            else -> (index + 1) % size
        }
        validatedTrackId = null
        safely { music.reset() }
        applied = null
        // Saving a queue index must never interrupt the primary speech decoder.
        safely { onIndexChanged(index) }
        apply()
    }

    private fun musicFailed() {
        if (closed) return
        musicError = true
        validatedTrackId = null
        safely { music.reset() }
    }

    private fun effectFailed() {
        if (closed) return
        effectError = true
        safely { effect.reset() }
    }

    fun snapshot(): Map<String, Any?> = mapOf(
        "mixIndex" to index.takeIf { requested.localEnabled && requested.localQueue.getOrNull(it) != null },
        "mixTrackId" to validatedTrackId.takeIf { !closed && requested.localEnabled },
        "mixError" to (musicError || effectError),
        "mixMusicPlaying" to (!closed && runCatching { music.playing }.getOrDefault(false)),
        "mixEffectPlaying" to (!closed && runCatching { effect.playing }.getOrDefault(false)),
    )

    override fun close() {
        if (closed) return
        closed = true
        audible = false
        validatedTrackId = null
        safely { music.reset() }
        safely { effect.reset() }
    }

    private inline fun safely(action: () -> Unit) {
        try { action() } catch (_: Exception) { /* Auxiliary playback cannot fail the book. */ }
    }
}

/** Reuses the existing owned-file/SAF validation. No online resolver or credentials. */
private class NativeNarrationMixLayer(
    private val context: Context,
    allowed: Set<String>,
    failure: () -> Unit,
    completed: ((String) -> Unit)?,
) : NativeNarrationMix.Layer {
    private val loop = NarrationLoop(allowed, failure, completed)

    override fun builtIn(key: String, volume: Float) =
        loop.update(context, key, volume) { "flutter_assets/$it" }

    override fun local(track: NativeNarrationMixTrack, volume: Float, repeat: Boolean) =
        loop.updateLocal(context, track.path, track.id, volume, repeat)

    override fun hold() = loop.hold()
    override fun reset() = loop.reset()
    override val playing: Boolean get() = loop.snapshot()["playing"] == true
}
