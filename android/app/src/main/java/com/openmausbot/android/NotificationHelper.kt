package com.openmausbot.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import org.json.JSONObject

/** Channels and the "a bot finished / needs you" notification the page asks for. */
object NotificationHelper {
    const val HARNESS_CHANNEL = "harness"
    const val MESSAGE_CHANNEL = "messages"

    const val EXTRA_BOT_ID = "com.openmausbot.android.BOT_ID"
    const val EXTRA_THREAD_ID = "com.openmausbot.android.THREAD_ID"

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(HARNESS_CHANNEL) == null) {
            manager.createNotificationChannel(
                NotificationChannel(
                    HARNESS_CHANNEL,
                    context.getString(R.string.harness_channel_name),
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = context.getString(R.string.harness_channel_description)
                    setShowBadge(false)
                    enableVibration(false)
                    setSound(null, null)
                },
            )
        }
        if (manager.getNotificationChannel(MESSAGE_CHANNEL) == null) {
            manager.createNotificationChannel(
                NotificationChannel(
                    MESSAGE_CHANNEL,
                    "Bots",
                    NotificationManager.IMPORTANCE_DEFAULT,
                ),
            )
        }
    }

    fun notificationsAllowed(context: Context): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        return manager.areNotificationsEnabled()
    }

    /** The page's own notification (desktopNotifications.show). False lets it fall back to its browser path. */
    fun showFromPage(context: Context, payload: JSONObject): Boolean {
        if (!notificationsAllowed(context)) return false
        ensureChannels(context)
        val title = payload.optString("title").ifBlank { "OpenMausBot" }
        val body = payload.optString("body")
        val tag = payload.optString("tag").ifBlank { "openmausbot:${payload.optString("botId")}" }
        val botId = payload.optString("botId").ifBlank { null }
        val threadId = payload.optString("threadId").ifBlank { null }
        val builder = Notification.Builder(context, MESSAGE_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_harness)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(false)
            .setContentIntent(openIntent(context, tag.hashCode(), botId, threadId))
        try {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return false
            manager.notify(tag, 1000, builder.build())
            return true
        } catch (_: SecurityException) {
            return false
        }
    }

    fun openIntent(context: Context, requestCode: Int, botId: String?, threadId: String?): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            if (botId != null) putExtra(EXTRA_BOT_ID, botId)
            if (threadId != null) putExtra(EXTRA_THREAD_ID, threadId)
        }
        return PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
