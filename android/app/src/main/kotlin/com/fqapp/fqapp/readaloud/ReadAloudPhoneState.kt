package com.fqapp.fqapp.readaloud

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.telephony.PhoneStateListener
import android.telephony.TelephonyManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/** Only call-state transitions leave this bridge. Phone numbers and call
 * metadata are never forwarded or persisted. */
@Suppress("DEPRECATION")
internal class ReadAloudPhoneState(
    private val context: Context,
    private val emit: (String) -> Unit,
) : PluginRegistry.RequestPermissionsResultListener {
    private var binding: ActivityPluginBinding? = null
    private var activity: Activity? = null
    private var permissionResult: MethodChannel.Result? = null
    private val telephony get() = context.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
    private var registered = false
    private var interrupted = false
    private var owner: String? = null
    private var listener: PhoneStateListener? = null

    fun attach(binding: ActivityPluginBinding) {
        this.binding = binding
        activity = binding.activity
        binding.addRequestPermissionsResultListener(this)
    }

    fun detach() {
        binding?.removeRequestPermissionsResultListener(this)
        binding = null
        activity = null
        permissionResult?.success(false)
        permissionResult = null
    }

    fun hasPermission() = ContextCompat.checkSelfPermission(context, Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED

    fun requestPermission(result: MethodChannel.Result) {
        if (hasPermission()) {
            result.success(true)
            return
        }
        val activity = activity
        if (activity == null || permissionResult != null) {
            result.success(false)
            return
        }
        permissionResult = result
        ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.READ_PHONE_STATE), REQUEST_CODE)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val result = permissionResult
        permissionResult = null
        result?.success(hasPermission())
        return true
    }

    fun configure(nextOwner: String, enabled: Boolean) {
        if (registered && owner == nextOwner && enabled && hasPermission()) return
        stop()
        owner = nextOwner
        if (!enabled || !hasPermission()) return
        val manager = telephony ?: return
        val callback = object : PhoneStateListener() {
            override fun onCallStateChanged(state: Int, ignoredNumber: String?) {
                if (!registered || owner != nextOwner) return
                when (state) {
                    TelephonyManager.CALL_STATE_RINGING, TelephonyManager.CALL_STATE_OFFHOOK -> {
                        if (!interrupted) {
                            interrupted = true
                            emit("read_aloud_phone_pause")
                        }
                    }
                    TelephonyManager.CALL_STATE_IDLE -> {
                        if (interrupted) {
                            interrupted = false
                            emit("read_aloud_phone_resume")
                        }
                    }
                }
            }
        }
        listener = callback
        registered = true
        try {
            manager.listen(callback, PhoneStateListener.LISTEN_CALL_STATE)
        } catch (_: SecurityException) {
            stop()
        } catch (_: RuntimeException) {
            stop()
        }
    }

    fun clear(expectedOwner: String) {
        if (owner == expectedOwner) stop()
    }

    fun stop() {
        registered = false
        interrupted = false
        owner = null
        val callback = listener
        listener = null
        if (callback != null) {
            try {
                telephony?.listen(callback, PhoneStateListener.LISTEN_NONE)
            } catch (_: RuntimeException) { }
        }
    }

    fun close() {
        stop()
        detach()
    }

    companion object {
        private const val REQUEST_CODE = 7391
    }
}
