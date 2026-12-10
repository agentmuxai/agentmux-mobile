package com.agentmux.agentmux_mobile

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

// Receives pushes. They are data-only messages: what arrives here is a kind and
// a sealed note this service does not open. The notification it shows says only
// that something arrived; the words are read, on this phone, when the person
// opens the app.
class AmxMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        PushChannel.bridge?.tokenChanged(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val kind = message.data["k"] ?: "info"
        val urgent = message.data["p"] == "urgent"
        show(this, kind, urgent)
    }

    companion object {
        private const val CHANNEL_NOTES = "agent_notes"
        private const val CHANNEL_URGENT = "agent_urgent"

        /** The only text a notification carries before the app opens it. */
        fun genericText(kind: String): String = when (kind) {
            "ask" -> "An agent is waiting for your answer"
            "code" -> "An agent is waiting for a code"
            else -> "An agent sent you a note"
        }

        fun show(context: Context, kind: String, urgent: Boolean) {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(
                    NotificationChannel(CHANNEL_NOTES, "Agent notes", NotificationManager.IMPORTANCE_DEFAULT)
                )
                manager.createNotificationChannel(
                    NotificationChannel(CHANNEL_URGENT, "Urgent agent notes", NotificationManager.IMPORTANCE_HIGH)
                )
            }
            val open = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra(PushChannel.EXTRA_OPEN, true)
            }
            val tap = PendingIntent.getActivity(
                context, 0, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val notification = NotificationCompat.Builder(context, if (urgent) CHANNEL_URGENT else CHANNEL_NOTES)
                .setSmallIcon(R.drawable.ic_stat_agentmux)
                .setContentTitle("AgentMux")
                .setContentText(genericText(kind))
                .setAutoCancel(true)
                .setContentIntent(tap)
                .setPriority(if (urgent) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
                .build()
            manager.notify(System.currentTimeMillis().toInt(), notification)
        }
    }
}
