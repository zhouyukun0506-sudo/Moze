package com.openmausbot.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import com.openmausbot.android.feature.flutter.MozeLaunchFields
import com.openmausbot.android.feature.flutter.MozeNotificationIdentity
import java.util.Locale
import java.util.UUID
import org.json.JSONObject

/** Channels and the "a bot finished / needs you" notification the page asks for. */
object NotificationHelper {
    const val HARNESS_CHANNEL = "harness"
    const val MESSAGE_CHANNEL = "messages"

    const val EXTRA_BOT_ID = "com.openmausbot.android.BOT_ID"
    const val EXTRA_THREAD_ID = "com.openmausbot.android.THREAD_ID"
    const val EXTRA_WORKSPACE_ID = "com.openmausbot.android.WORKSPACE_ID"
    const val EXTRA_WORKSPACE_MODE = "com.openmausbot.android.WORKSPACE_MODE"
    const val EXTRA_DEVICE_ID = "com.openmausbot.android.DEVICE_ID"
    const val EXTRA_MESSAGE_ID = "com.openmausbot.android.MESSAGE_ID"
    const val EXTRA_TURN_ID = "com.openmausbot.android.TURN_ID"
    const val EXTRA_RUN_ID = "com.openmausbot.android.RUN_ID"
    const val EXTRA_NOTICE_ID = "com.openmausbot.android.NOTICE_ID"
    const val EXTRA_LAUNCH_EVENT_ID = "com.openmausbot.android.LAUNCH_EVENT_ID"
    const val EXTRA_REMINDER_ID = "com.openmausbot.android.REMINDER_ID"
    const val EXTRA_DOC_ID = "com.openmausbot.android.DOC_ID"
    const val EXTRA_DOC_VERSION_ID = "com.openmausbot.android.DOC_VERSION_ID"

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
        val baseTag = payload.optString("tag").ifBlank { "openmausbot:${payload.optString("botId")}" }
        fun field(name: String): String? =
            if (payload.isNull(name)) null else payload.optString(name).trim().takeIf { it.isNotEmpty() }
        val botId = MozeLaunchFields.cleanRef(field("botId"))
        val threadId = MozeLaunchFields.cleanRef(field("threadId"))
        val turnId = MozeLaunchFields.cleanRef(field("turnId"))
        val runId = MozeLaunchFields.cleanRef(field("runId"))
        val noticeId = MozeLaunchFields.cleanRef(field("noticeId"))
        val workspace = field("workspace")
        var workspaceId = field("workspaceId")
        var workspaceMode = field("workspaceMode")
        if (workspaceId == null && workspace != null) {
            if (workspace == "local") {
                workspaceId = "local"
            } else if (workspace.startsWith("mac:")) {
                workspaceMode = "mac"
                workspaceId = workspace.substring(4)
            }
        }
        val deviceId = MozeLaunchFields.cleanRef(field("deviceId"))
        val messageId = MozeLaunchFields.cleanRef(field("messageId"))
        // A banner with an exact notice/turn/run/message keeps one identity so
        // re-posting it updates that banner. A payload with none gets a fresh
        // identity per post so two anonymous banners never overwrite each other.
        val exact = MozeNotificationIdentity.derivedIdentity(baseTag, botId, threadId, noticeId, turnId, runId, messageId)
        val identity = MozeLaunchFields.cleanId(field("eventId"), 120)
            ?: exact
            ?: UUID.randomUUID().toString()
        // The tap event id is stable for one notification identity; two
        // different notices (A then B) get different events, tags and
        // PendingIntents, so tapping A always opens A's own run.
        val eventId = MozeLaunchFields.cleanId(field("eventId"), 120) ?: identity
        val storageTag = MozeNotificationIdentity.storageTag(baseTag, identity)
        val requestCode = MozeNotificationIdentity.requestCode(storageTag)
        val builder = Notification.Builder(context, MESSAGE_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_harness)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(false)
            .setContentIntent(openIntent(
                context,
                requestCode,
                botId,
                threadId,
                workspaceId = workspaceId,
                workspaceMode = workspaceMode,
                deviceId = deviceId,
                messageId = messageId,
                eventId = eventId,
                turnId = turnId,
                runId = runId,
                noticeId = noticeId,
                identityKey = storageTag,
            ))
        if (!botId.isNullOrBlank() && !threadId.isNullOrBlank() && workspaceId != "mac") {
            builder.addAction(
                NotificationReplyReceiver.buildAction(
                    context = context,
                    requestCode = requestCode,
                    botId = botId,
                    threadId = threadId,
                    storageTag = storageTag,
                ),
            )
        }
        try {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return false
            manager.notify(storageTag, 1000, builder.build())
            return true
        } catch (_: SecurityException) {
            return false
        }
    }

    fun openIntent(
        context: Context,
        requestCode: Int,
        botId: String?,
        threadId: String?,
        workspaceId: String? = null,
        workspaceMode: String? = null,
        deviceId: String? = null,
        messageId: String? = null,
        eventId: String? = null,
        turnId: String? = null,
        runId: String? = null,
        noticeId: String? = null,
        identityKey: String? = null,
        reminderId: String? = null,
        docId: String? = null,
        docVersionId: String? = null,
    ): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            // Distinct data + requestCode per notification identity keeps old
            // PendingIntents (A) intact when a newer banner (B) is posted.
            if (!identityKey.isNullOrBlank()) {
                data = Uri.parse("openmausbot://notification/" + Uri.encode(identityKey))
            }
            if (botId != null) putExtra(EXTRA_BOT_ID, botId)
            if (threadId != null) putExtra(EXTRA_THREAD_ID, threadId)
            if (!workspaceId.isNullOrBlank()) putExtra(EXTRA_WORKSPACE_ID, workspaceId)
            if (!workspaceMode.isNullOrBlank()) putExtra(EXTRA_WORKSPACE_MODE, workspaceMode)
            if (!deviceId.isNullOrBlank()) putExtra(EXTRA_DEVICE_ID, deviceId)
            if (!messageId.isNullOrBlank()) putExtra(EXTRA_MESSAGE_ID, messageId)
            if (!turnId.isNullOrBlank()) putExtra(EXTRA_TURN_ID, turnId)
            if (!runId.isNullOrBlank()) putExtra(EXTRA_RUN_ID, runId)
            if (!noticeId.isNullOrBlank()) putExtra(EXTRA_NOTICE_ID, noticeId)
            if (!reminderId.isNullOrBlank()) putExtra(EXTRA_REMINDER_ID, reminderId)
            if (!docId.isNullOrBlank()) putExtra(EXTRA_DOC_ID, docId)
            if (!docVersionId.isNullOrBlank()) putExtra(EXTRA_DOC_VERSION_ID, docVersionId)
            putExtra(
                EXTRA_LAUNCH_EVENT_ID,
                eventId?.takeIf { it.isNotBlank() } ?: UUID.randomUUID().toString(),
            )
        }
        return PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /** F3 0.7.0 active reminder: explicit title/body chosen by local assistant. */
    fun showV070Reminder(context: Context, payload: JSONObject): Boolean {
        if (!notificationsAllowed(context)) return false
        ensureChannels(context)
        val reminderId = MozeLaunchFields.cleanRef(payload.optString("reminderId")) ?: return false
        val hideBody = payload.optBoolean("hideBody", true)
        val title = payload.optString("title").trim().takeIf { it.isNotEmpty() }?.take(80) ?: "Moze 提醒"
        val body = if (hideBody) (if (Locale.getDefault().language == "zh") "轻点打开查看安排" else "Tap to open") else payload.optString("body").trim().take(160)
        val workspace = payload.optString("workspace").trim().takeIf { it.isNotEmpty() }
        var workspaceId: String? = null
        var workspaceMode: String? = null
        if (workspace == "local") workspaceId = "local" else if (workspace != null && workspace.startsWith("mac:")) {
            workspaceMode = "mac"; workspaceId = workspace.substring(4)
        }
        val itemRef = MozeLaunchFields.cleanRef(payload.optString("targetRef"))
        val storageTag = MozeNotificationIdentity.storageTag("v070", reminderId)
        val requestCode = MozeNotificationIdentity.requestCode(storageTag)
        val eventId = "v070_${reminderId}_${payload.optLong("dueAtMs", System.currentTimeMillis())}"
        val builder = Notification.Builder(context, MESSAGE_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_harness)
            .setContentTitle(if (hideBody) (if (Locale.getDefault().language == "zh") "Moze 提醒" else "Moze reminder") else title)
            .setContentText(body.ifEmpty { "轻点打开查看安排" })
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(openIntent(
                context = context, requestCode = requestCode, botId = null, threadId = null,
                workspaceId = workspaceId, workspaceMode = workspaceMode, eventId = eventId,
                identityKey = storageTag, reminderId = reminderId,
            ))
        return try {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return false
            manager.notify(storageTag, 2001, builder.build())
            true
        } catch (_: SecurityException) { false }
    }

    /** F6: privacy-redacted follow-up reminder notification (no message body in lockscreen banner). */
    fun showFollowUpReminder(context: Context, payload: JSONObject): Boolean {
        if (!notificationsAllowed(context)) return false
        ensureChannels(context)
        val reminderId = MozeLaunchFields.cleanRef(payload.optString("reminderId")) ?: return false
        val hideBody = payload.optBoolean("hideBody", true)
        val customTitle = payload.optString("title").trim()
        val isZh = java.util.Locale.getDefault().language == "zh"
        val notifTitle = if (hideBody || customTitle.isEmpty()) {
            if (isZh) "跟进提醒" else "Follow-up reminder"
        } else {
            customTitle.take(80)
        }
        val notifBody = if (isZh) "轻点回到对应原消息" else "Tap to return to the linked item"
        val workspace = payload.optString("workspace").trim().takeIf { it.isNotEmpty() }
        var workspaceId: String? = null
        var workspaceMode: String? = null
        if (workspace == "local") {
            workspaceId = "local"
        } else if (workspace != null && workspace.startsWith("mac:")) {
            workspaceMode = "mac"
            workspaceId = workspace.substring(4)
        }
        val deviceId = MozeLaunchFields.cleanRef(payload.optString("deviceId"))
        val botId = MozeLaunchFields.cleanRef(payload.optString("botId"))
        val groupId = MozeLaunchFields.cleanRef(payload.optString("groupId"))
        val threadId = MozeLaunchFields.cleanRef(payload.optString("threadId"))
        val messageId = MozeLaunchFields.cleanRef(payload.optString("messageId"))
        val runId = MozeLaunchFields.cleanRef(payload.optString("runId"))
        val docId = MozeLaunchFields.cleanRef(payload.optString("docId"))
        val docVersionId = MozeLaunchFields.cleanRef(payload.optString("docVersionId"))
        val storageTag = MozeNotificationIdentity.storageTag("followup", reminderId)
        val requestCode = MozeNotificationIdentity.requestCode(storageTag)
        val eventId = "rem_${reminderId}_${payload.optLong("dueAtMs", System.currentTimeMillis())}"
        val builder = Notification.Builder(context, MESSAGE_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_harness)
            .setContentTitle(notifTitle)
            .setContentText(notifBody)
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(
                openIntent(
                    context = context,
                    requestCode = requestCode,
                    botId = botId ?: groupId,
                    threadId = threadId,
                    workspaceId = workspaceId,
                    workspaceMode = workspaceMode,
                    deviceId = deviceId,
                    messageId = messageId,
                    eventId = eventId,
                    runId = runId,
                    identityKey = storageTag,
                    reminderId = reminderId,
                    docId = docId,
                    docVersionId = docVersionId,
                ),
            )
        return try {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return false
            manager.notify(storageTag, 1001, builder.build())
            true
        } catch (_: SecurityException) {
            false
        }
    }
}
