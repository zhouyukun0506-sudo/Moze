package com.openmausbot.android.feature.flutter

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import com.openmausbot.android.NotificationHelper
import org.json.JSONArray
import org.json.JSONObject

/** F3 active reminders for schedules/follow-ups; persisted and rescheduled. */
object MozeV070Reminders {
    private const val PREFS = "moze_v070_reminders_v1"
    private const val KEY_ITEMS = "items"
    const val ACTION_FIRE = "com.openmausbot.android.ACTION_FIRE_V070_REMINDER"
    const val EXTRA_PAYLOAD = "v070_reminder_payload"

    fun permissionState(context: Context): Map<String, Any?> {
        val notif = NotificationHelper.notificationsAllowed(context)
        val alarm = context.getSystemService(AlarmManager::class.java)
        val exact = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) alarm?.canScheduleExactAlarms() == true else true
        return mapOf(
            "granted" to notif,
            "exactAlarmAllowed" to exact,
            "platform" to "android",
            "reason" to when {
                !notif -> "system_notifications_disabled"
                !exact -> "exact_alarm_restricted"
                else -> null
            },
        )
    }

    private fun cleanId(value: Any?): String? {
        val s = (value as? String)?.trim().orEmpty()
        if (s.isEmpty() || s.length > 120 || s.any { it.code < 0x20 || it.code == 0x7f }) return null
        return s
    }

    private fun loadAll(context: Context): LinkedHashMap<String, JSONObject> {
        val out = LinkedHashMap<String, JSONObject>()
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_ITEMS, "[]") ?: "[]"
        val arr = runCatching { JSONArray(raw) }.getOrElse { JSONArray() }
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val id = cleanId(o.optString("reminderId")) ?: continue
            out[id] = o
        }
        return out
    }

    private fun saveAll(context: Context, items: Map<String, JSONObject>) {
        val arr = JSONArray()
        for (o in items.values) arr.put(o)
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY_ITEMS, arr.toString()).apply()
    }

    private fun payloadFor(item: Map<*, *>, reminderId: String): JSONObject? {
        val due = (item["dueAtMs"] as? Number)?.toLong() ?: return null
        if (due <= 0L) return null
        val title = (item["title"] as? String)?.trim()?.take(80).orEmpty()
        val body = (item["body"] as? String)?.trim()?.take(160).orEmpty()
        val o = JSONObject()
            .put("reminderId", reminderId)
            .put("dueAtMs", due)
            .put("title", title.ifEmpty { "Moze 提醒" })
            .put("body", body.ifEmpty { "轻点打开查看安排" })
            .put("hideBody", item["hideBody"] == true)
        for (k in listOf("workspace", "targetKind", "targetRef", "eventId", "itemId")) {
            val v = (item[k] as? String)?.trim()?.takeIf { it.isNotEmpty() && it.length <= 200 }
            if (v != null) o.put(k, v)
        }
        return o
    }

    fun sync(context: Context, rawItems: List<*>): Map<String, Any?> {
        val existing = loadAll(context)
        val next = LinkedHashMap<String, JSONObject>()
        for (item in rawItems) {
            val map = item as? Map<*, *> ?: continue
            val status = (map["status"] as? String).orEmpty()
            if (status == "done" || status == "cancelled" || status == "completed") continue
            val id = cleanId(map["reminderId"]) ?: continue
            val payload = payloadFor(map, id) ?: continue
            next[id] = payload
        }
        val removed = existing.keys.filter { !next.containsKey(it) }
        for (id in removed) cancelAlarmAndNotification(context, id)
        saveAll(context, next)
        val now = System.currentTimeMillis()
        for ((id, payload) in next) {
            val due = payload.optLong("dueAtMs", 0L)
            if (due > now) scheduleAlarm(context, id, due, payload)
        }
        val state = permissionState(context) + mapOf("synced" to next.size)
        return state
    }

    fun rescheduleAll(context: Context) {
        val now = System.currentTimeMillis()
        for ((id, payload) in loadAll(context)) {
            val due = payload.optLong("dueAtMs", 0L)
            if (due <= 0L) continue
            if (due <= now) NotificationHelper.showV070Reminder(context, payload)
            else scheduleAlarm(context, id, due, payload)
        }
    }

    fun handleFired(context: Context, intent: Intent) {
        val raw = intent.getStringExtra(EXTRA_PAYLOAD) ?: return
        val payload = runCatching { JSONObject(raw) }.getOrNull() ?: return
        val id = cleanId(payload.optString("reminderId")) ?: return
        val all = loadAll(context)
        val stored = all[id] ?: return
        // One-shot record: remove before showing so BOOT_COMPLETED, TIME_SET
        // or TIMEZONE_CHANGED cannot replay the same reminder after a restart.
        all.remove(id)
        saveAll(context, all)
        NotificationHelper.showV070Reminder(context, stored)
    }

    fun cancelAll(context: Context) {
        for (id in loadAll(context).keys) cancelAlarmAndNotification(context, id)
        saveAll(context, emptyMap())
    }

    private fun scheduleAlarm(context: Context, reminderId: String, dueAtMs: Long, payload: JSONObject) {
        val alarm = context.getSystemService(AlarmManager::class.java) ?: return
        val pending = pendingIntent(context, reminderId, payload)
        val triggerAt = maxOf(dueAtMs, System.currentTimeMillis() + 500L)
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
        alarm?.cancel(pendingIntent(context, reminderId, null))
        val tag = MozeNotificationIdentity.storageTag("v070", reminderId)
        context.getSystemService(NotificationManager::class.java)?.cancel(tag, 2001)
    }

    private fun pendingIntent(context: Context, reminderId: String, payload: JSONObject?): PendingIntent {
        val req = MozeNotificationIdentity.requestCode("v070:$reminderId")
        val intent = Intent(context, MozeV070ReminderReceiver::class.java).apply {
            action = ACTION_FIRE
            if (payload != null) putExtra(EXTRA_PAYLOAD, payload.toString())
        }
        return PendingIntent.getBroadcast(
            context, req, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}

class MozeV070ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            MozeV070Reminders.ACTION_FIRE -> MozeV070Reminders.handleFired(context, intent)
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED -> MozeV070Reminders.rescheduleAll(context)
        }
    }
}
