package com.openmausbot.android

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import org.json.JSONObject
import java.util.UUID

/**
 * Moze 1.0.0 inline notification reply receiver: lets the user respond to
 * bot questions (`NEEDS INPUT`) directly from the Android notification shade
 * without opening the app.
 */
class NotificationReplyReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_INLINE_REPLY) return
        val bundle = RemoteInput.getResultsFromIntent(intent) ?: return
        val text = bundle.getCharSequence(KEY_REPLY_TEXT)?.toString()?.trim().orEmpty()
        if (text.isBlank()) return
        val botId = intent.getStringExtra(NotificationHelper.EXTRA_BOT_ID)?.trim().orEmpty()
        val threadId = intent.getStringExtra(NotificationHelper.EXTRA_THREAD_ID)?.trim().orEmpty()
        val tag = intent.getStringExtra(EXTRA_NOTIFICATION_TAG)?.trim().orEmpty()
        if (botId.isBlank() || threadId.isBlank()) return

        val pendingResult = goAsync()
        val appContext = context.applicationContext
        Thread({
            try {
                val payload = JSONObject()
                    .put("threadId", threadId)
                    .put("text", text)
                    .put("sendId", UUID.randomUUID().toString())
                    .put("mode", "chat")
                val http = BackendClient.authorized(
                    appContext,
                    "POST",
                    "/api/bots/${android.net.Uri.encode(botId)}/messages",
                    body = payload.toString(),
                    timeoutMs = 15_000,
                )
                val ok = http.code in 200..299
                val manager = appContext.getSystemService(NotificationManager::class.java)
                if (tag.isNotBlank() && manager != null) {
                    NotificationHelper.ensureChannels(appContext)
                    val summary = if (ok) "Sent: $text" else "Failed (${http.code}) — tap to open"
                    val updated = Notification.Builder(appContext, NotificationHelper.MESSAGE_CHANNEL)
                        .setSmallIcon(R.drawable.ic_stat_harness)
                        .setContentTitle(if (ok) "Replied" else "Reply failed")
                        .setContentText(summary)
                        .setAutoCancel(true)
                        .build()
                    runCatching { manager.notify(tag, 1000, updated) }
                }
            } catch (_: Throwable) {
                // Keep notification intact for tap-to-open retry on network/harness failure.
            } finally {
                pendingResult.finish()
            }
        }, "omb-notif-reply").start()
    }

    companion object {
        const val ACTION_INLINE_REPLY = "com.openmausbot.android.action.INLINE_REPLY"
        const val KEY_REPLY_TEXT = "moze_reply_text"
        const val EXTRA_NOTIFICATION_TAG = "com.openmausbot.android.NOTIFICATION_TAG"

        fun buildAction(
            context: Context,
            requestCode: Int,
            botId: String,
            threadId: String,
            storageTag: String,
        ): Notification.Action {
            val remoteInput = RemoteInput.Builder(KEY_REPLY_TEXT)
                .setLabel("Reply")
                .build()
            val intent = Intent(context, NotificationReplyReceiver::class.java).apply {
                action = ACTION_INLINE_REPLY
                putExtra(NotificationHelper.EXTRA_BOT_ID, botId)
                putExtra(NotificationHelper.EXTRA_THREAD_ID, threadId)
                putExtra(EXTRA_NOTIFICATION_TAG, storageTag)
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
            val pending = PendingIntent.getBroadcast(context, requestCode xor 0x5245, intent, flags)
            return Notification.Action.Builder(
                Icon.createWithResource(context, R.drawable.ic_stat_harness),
                "Reply",
                pending,
            ).addRemoteInput(remoteInput).setAllowGeneratedReplies(true).build()
        }
    }
}
