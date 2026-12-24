package com.openmausbot.android.feature.flutter

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import com.openmausbot.android.NotificationHelper
import org.json.JSONArray
import org.json.JSONObject

/**
 * Persists and schedules F6 follow-up reminders with AlarmManager.
 * Stores only routing metadata and due timestamps (never message bodies).
 * Survives app restart, device reboot, and timezone/clock changes.
 */
object MozeReminderScheduler {
    private const val PREFS = "moze_followup_reminders_v1"
    private const val KEY_ITEMS = "items"
    const val ACTION_FIRE_REMINDER = "com.openmausbot.android.ACTION_FIRE_FOLLOWUP_REMINDER"
    const val EXTRA_REMINDER_PAYLOAD = "reminder_payload"

    fun permissionState(context: Context): Map<String, Any?> {
        val notifAllowed = NotificationHelper.notificationsAllowed(context)
        val alarm = context.getSystemService(AlarmManager::class.java)
        val exactAllowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            alarm?.canScheduleExactAlarms() == true
        } else {
            true
        }
        val reason = when {
            !notifAllowed -> "system_notifications_disabled"
            !exactAllowed -> "exact_alarm_restricted"
            else -> null
        }
        return mapOf(
            "granted" to notifAllowed,
            "exactAlarmAllowed" to exactAllowed,
            "platform" to "android",
            "reason" to reason,
        )
    }

    fun schedule(context: Context, args: Map<*, *>): Map<String, Any?> {
        val reminderId = MozeLaunchFields.cleanRef(args["reminderId"])
            ?: throw IllegalArgumentException("Invalid reminderId")
        val dueAtMs = (args["dueAtMs"] as? Number)?.toLong() ?: 0L
        if (dueAtMs <= 0L) throw IllegalArgumentException("Invalid dueAtMs")

        val payload = toJsonPayload(args, reminderId, dueAtMs)
        upsertStored(context, reminderId, payload)
        scheduleAlarm(context, reminderId, dueAtMs, payload)
        return permissionState(context) + mapOf("scheduled" to true, "reminderId" to reminderId)
    }

    fun cancel(context: Context, reminderIdRaw: String?): Boolean {
        val reminderId = MozeLaunchFields.cleanRef(reminderIdRaw) ?: return false
        removeStored(context, reminderId)
        cancelAlarmAndNotification(context, reminderId)
        return true
    }

    fun syncAll(context: Context, rawItems: List<*>): Map<String, Any?> {
        val existing = loadAll(context)
        val nextMap = LinkedHashMap<String, JSONObject>()
        for (item in rawItems) {
            val map = item as? Map<*, *> ?: continue
            val id = MozeLaunchFields.cleanRef(map["reminderId"]) ?: continue
            val status = (map["status"] as? String).orEmpty()
            if (status == "done" || status == "completed" || status == "cancelled") continue
            val due = (map["dueAtMs"] as? Number)?.toLong() ?: continue
            val payload = toJsonPayload(map, id, due)
            nextMap[id] = payload
        }
        for (oldId in existing.keys) {
            if (!nextMap.containsKey(oldId)) {
                cancelAlarmAndNotification(context, oldId)
            }
        }
        saveAll(context, nextMap)
        val now = System.currentTimeMillis()
        for ((id, payload) in nextMap) {
            val due = payload.optLong("dueAtMs", 0L)
            if (due > now) {
                scheduleAlarm(context, id, due, payload)
            }
        }
        return permissionState(context) + mapOf("synced" to nextMap.size)
    }

    fun rescheduleAll(context: Context) {
        val items = loadAll(context)
        val now = System.currentTimeMillis()
        for ((id, payload) in items) {
            val due = payload.optLong("dueAtMs", 0L)
            if (due <= 0L) continue
            if (due <= now) {
                NotificationHelper.showFollowUpReminder(context, payload)
            } else {
                scheduleAlarm(context, id, due, payload)
            }
        }
    }

    fun handleFiredIntent(context: Context, intent: Intent) {
        val raw = intent.getStringExtra(EXTRA_REMINDER_PAYLOAD) ?: return
        val payload = runCatching { JSONObject(raw) }.getOrNull() ?: return
        val reminderId = MozeLaunchFields.cleanRef(payload.optString("reminderId")) ?: return
        // Re-verify the reminder is still active in local store (not cancelled/completed before firing).
        val stored = loadAll(context)[reminderId] ?: return
        NotificationHelper.showFollowUpReminder(context, stored)
    }

    private fun scheduleAlarm(context: Context, reminderId: String, dueAtMs: Long, payload: JSONObject) {
        val alarm = context.getSystemService(AlarmManager::class.java) ?: return
        val pending = pendingAlarmIntent(context, reminderId, payload)
        val now = System.currentTimeMillis()
        val triggerAt = maxOf(dueAtMs, now + 500L)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !alarm.canScheduleExactAlarms()) {
                alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pending)
            } else {
                alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pending)
            }
        } catch (_: SecurityException) {
            alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pending)
        }
    }

    private fun cancelAlarmAndNotification(context: Context, reminderId: String) {
        val alarm = context.getSystemService(AlarmManager::class.java)
        alarm?.cancel(pendingAlarmIntent(context, reminderId, null))
        val storageTag = MozeNotificationIdentity.storageTag("followup", reminderId)
        val nm = context.getSystemService(NotificationManager::class.java)
        nm?.cancel(storageTag, 1001)
    }

    private fun pendingAlarmIntent(context: Context, reminderId: String, payload: JSONObject?): PendingIntent {
        val reqCode = MozeNotificationIdentity.requestCode("followup:$reminderId")
        val intent = Intent(context, MozeReminderReceiver::class.java).apply {
            action = ACTION_FIRE_REMINDER
            if (payload != null) putExtra(EXTRA_REMINDER_PAYLOAD, payload.toString())
        }
        return PendingIntent.getBroadcast(
            context,
            reqCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun toJsonPayload(args: Map<*, *>, reminderId: String, dueAtMs: Long): JSONObject {
        val obj = JSONObject()
            .put("reminderId", reminderId)
            .put("dueAtMs", dueAtMs)
            .put("hideBody", args["hideBody"] != false)
        for (key in listOf("workspace", "deviceId", "targetKind", "botId", "groupId", "threadId", "messageId", "runId", "docId", "docVersionId", "title")) {
            val v = (args[key] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            if (v != null) obj.put(key, v.take(200))
        }
        return obj
    }

    private fun loadAll(context: Context): LinkedHashMap<String, JSONObject> {
        val out = LinkedHashMap<String, JSONObject>()
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_ITEMS, "[]") ?: "[]"
        val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return out
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            val id = MozeLaunchFields.cleanRef(item.optString("reminderId")) ?: continue
            out[id] = item
        }
        return out
    }

    private fun saveAll(context: Context, map: Map<String, JSONObject>) {
        val arr = JSONArray()
        for (item in map.values) arr.put(item)
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY_ITEMS, arr.toString()).apply()
    }

    private fun upsertStored(context: Context, reminderId: String, payload: JSONObject) {
        val map = loadAll(context)
        map[reminderId] = payload
        saveAll(context, map)
    }

    private fun removeStored(context: Context, reminderId: String) {
        val map = loadAll(context)
        if (map.remove(reminderId) != null) saveAll(context, map)
    }
}
