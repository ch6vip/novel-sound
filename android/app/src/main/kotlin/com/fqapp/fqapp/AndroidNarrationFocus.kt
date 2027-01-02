package com.fqapp.fqapp

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import com.fqapp.fqapp.readaloud.ReadAloudPlaybackPolicy

/** Flutter shared_preferences stores bools in this legacy preferences file. */
internal fun pauseWhenDucked(context: Context): Boolean = try {
    context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        .getBoolean("flutter.tts_pause_when_ducked", false)
} catch (_: ClassCastException) {
    false
}

internal class AndroidNarrationFocus(
    context: Context,
    handler: Handler,
    private val ignoreAudioFocus: () -> Boolean = { ReadAloudPlaybackPolicy.ignoreAudioFocus },
    notify: (String, String) -> Unit,
) {
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var focusRequest: AudioFocusRequest? = null
    private var listener: AudioManager.OnAudioFocusChangeListener? = null
    val session = NarrationFocus(
        request = request@{ pauseForDuck, changed ->
            if (ignoreAudioFocus()) return@request true
            val callback = AudioManager.OnAudioFocusChangeListener { change ->
                handler.post { changed(change) }
            }
            listener = callback
            @Suppress("DEPRECATION")
            val result = if (Build.VERSION.SDK_INT >= 26) {
                val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                    .setAcceptsDelayedFocusGain(false)
                    .setWillPauseWhenDucked(pauseForDuck)
                    .setOnAudioFocusChangeListener(callback, handler)
                    .build()
                focusRequest = request
                audio.requestAudioFocus(request)
            } else {
                audio.requestAudioFocus(callback, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
            }
            result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        },
        abandon = {
            if (Build.VERSION.SDK_INT >= 26) {
                focusRequest?.let { audio.abandonAudioFocusRequest(it) }
            } else {
                @Suppress("DEPRECATION")
                listener?.let { audio.abandonAudioFocus(it) }
            }
            focusRequest = null
            listener = null
        },
        notify = notify,
        pauseWhenDucked = { pauseWhenDucked(context) }
    )
}
