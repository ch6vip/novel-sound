// Adapted from Legado NG 18f1160b ReadAloudMotionEnvironment.
// SPDX-License-Identifier: GPL-3.0-or-later
package com.fqapp.fqapp.readaloud

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.database.ContentObserver
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import io.flutter.plugin.common.EventChannel

/** Reads system state only. No screenshot, display or media permissions. */
internal class ReadAloudMotionEnvironment(private val context: Context) : EventChannel.StreamHandler {
    private var events: EventChannel.EventSink? = null
    private var receiverRegistered = false
    private var observerRegistered = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) { publish() }
    }
    private val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
        override fun onChange(selfChange: Boolean) { publish() }
    }

    @Suppress("DEPRECATION")
    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        close()
        events = sink
        try {
            val filter = IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            else context.registerReceiver(receiver, filter)
            receiverRegistered = true
            context.contentResolver.registerContentObserver(
                Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE), false, observer,
            )
            observerRegistered = true
            publish()
        } catch (error: Exception) {
            sink.error("motion_environment_unavailable", error.message, null)
            close()
        }
    }

    private fun publish() {
        try {
            val power = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            // Read the changed setting directly instead of waiting for this
            // process's ValueAnimator duration-scale cache to catch up.
            val animatorsEnabled = Settings.Global.getFloat(
                context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f,
            ) > 0f
            events?.success(power?.isPowerSaveMode != true && animatorsEnabled)
        } catch (error: Exception) {
            events?.error("motion_environment_unavailable", error.message, null)
            close()
        }
    }

    override fun onCancel(arguments: Any?) { close() }

    fun close() {
        if (receiverRegistered) {
            runCatching { context.unregisterReceiver(receiver) }
            receiverRegistered = false
        }
        if (observerRegistered) {
            runCatching { context.contentResolver.unregisterContentObserver(observer) }
            observerRegistered = false
        }
        events = null
    }
}
