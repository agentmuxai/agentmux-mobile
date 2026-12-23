package com.agentmux.agentmux_mobile

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.TimeZone

// Notifications on Android: the permission, the token Firebase Cloud Messaging
// gives this install, and the tap that opens the app. Firebase is only reached
// when the build carries a Firebase configuration; without one every call that
// needs it answers "not_configured" and the app shows that notifications are
// not available in this build.
class PushChannel(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, NAME)
    private var pendingPermission: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler(this)
        bridge = this
    }

    fun dispose() {
        if (bridge === this) bridge = null
        channel.setMethodCallHandler(null)
    }

    /** A new token from the service (FCM replaced it). */
    fun tokenChanged(token: String) = activity.runOnUiThread { channel.invokeMethod("token", token) }

    /** The person tapped a notification while the app was running. */
    fun opened() = activity.runOnUiThread { channel.invokeMethod("opened", null) }

    fun onPermissionResult(granted: Boolean) {
        pendingPermission?.success(granted)
        pendingPermission = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "requestPermission" -> requestPermission(result)
            "permission" -> result.success(if (notificationsOn()) "granted" else "denied")
            "token" -> token(result)
            "takeLaunchOpen" -> {
                val was = launchedByNotification
                launchedByNotification = false
                result.success(was)
            }
            "info" -> result.success(
                mapOf(
                    "name" to listOf(Build.MANUFACTURER, Build.MODEL)
                        .filter { it.isNotBlank() }
                        .joinToString(" ")
                        .replaceFirstChar { it.uppercase() },
                    "tz" to TimeZone.getDefault().id,
                )
            )
            else -> result.notImplemented()
        }
    }

    /** Whether a note would be shown: the person can block the app's notes in any version. */
    private fun notificationsOn() = NotificationManagerCompat.from(activity).areNotificationsEnabled()

    private fun requestPermission(result: MethodChannel.Result) {
        // Before Android 13 there is no runtime permission to ask for.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(notificationsOn())
            return
        }
        pendingPermission?.success(false)
        pendingPermission = result
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQUEST_CODE,
        )
    }

    private fun token(result: MethodChannel.Result) {
        try {
            FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                val token = if (task.isSuccessful) task.result else null
                if (!token.isNullOrEmpty()) {
                    result.success(token)
                } else {
                    // Configured, but none to be had now (no connection).
                    result.error("no_token", "no push token", null)
                }
            }
        } catch (e: IllegalStateException) {
            // No default Firebase app: this build was made without a Firebase config.
            result.error("not_configured", "no Firebase configuration in this build", null)
        }
    }

    companion object {
        const val NAME = "com.agentmux.agentmux_mobile/push"
        const val REQUEST_CODE = 4711
        const val EXTRA_OPEN = "amx_open_notifications"

        /** The live channel, so the messaging service can hand it a new token. */
        @Volatile
        var bridge: PushChannel? = null

        /** Set when the activity was started by a tap on a notification. */
        @Volatile
        var launchedByNotification = false
    }
}
