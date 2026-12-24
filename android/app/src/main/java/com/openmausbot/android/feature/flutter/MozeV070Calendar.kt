package com.openmausbot.android.feature.flutter

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.CalendarContract
import android.text.TextUtils
import androidx.core.content.ContextCompat
import org.json.JSONArray
import java.util.Calendar
import java.util.TimeZone

/**
 * Moze 0.7.0 F2 real device calendar bridge (Android CalendarContract).
 * Reads only the requested window, never treats missing permission as empty,
 * verifies writes by reading back, and distinguishes external changes.
 */
object MozeV070Calendar {
    private val readPerms = arrayOf(Manifest.permission.READ_CALENDAR)
    private val writePerms = arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)

    fun readPermissions(): Array<String> = readPerms
    fun writePermissions(): Array<String> = writePerms

    private fun hasRead(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED

    private fun hasWrite(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED

    fun permissionState(context: Context): Map<String, Any?> {
        val read = hasRead(context)
        val write = hasWrite(context)
        return mapOf(
            "platform" to "android",
            "available" to true,
            "readGranted" to read,
            "writeGranted" to write,
            "reason" to when {
                !read -> "read_permission_missing"
                !write -> "write_permission_missing"
                else -> null
            },
        )
    }

    private fun error(code: String, message: String, extra: Map<String, Any?> = emptyMap()): Map<String, Any?> =
        mapOf("ok" to false, "status" to code, "code" to code, "error" to message) + extra

    fun listCalendars(context: Context): Map<String, Any?> {
        if (!hasRead(context)) return error("permission_denied", "未授权读取日历")
        val out = JSONArray()
        try {
            val projection = arrayOf(
                CalendarContract.Calendars._ID,
                CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
                CalendarContract.Calendars.ACCOUNT_NAME,
                CalendarContract.Calendars.CALENDAR_COLOR,
                CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL,
                CalendarContract.Calendars.IS_PRIMARY,
                CalendarContract.Calendars.VISIBLE,
            )
            context.contentResolver.query(
                CalendarContract.Calendars.CONTENT_URI, projection, null, null,
                "${CalendarContract.Calendars.CALENDAR_DISPLAY_NAME} COLLATE NOCASE",
            )?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    val name = c.getString(1) ?: "日历 $id"
                    val account = c.getString(2) ?: ""
                    val color = if (c.isNull(3)) null else c.getInt(3)
                    val access = if (c.isNull(4)) 0 else c.getInt(4)
                    val readOnly = access <= CalendarContract.Calendars.CAL_ACCESS_READ
                    val primary = !c.isNull(5) && c.getInt(5) == 1
                    out.put(org.json.JSONObject()
                        .put("id", id.toString()).put("name", name).put("account", account)
                        .put("color", color).put("readOnly", readOnly).put("primary", primary))
                }
            }
        } catch (e: SecurityException) {
            return error("permission_denied", "读取日历被拒绝")
        } catch (e: Throwable) {
            return error("calendar_unavailable", e.message ?: "无法读取系统日历")
        }
        return mapOf("ok" to true, "calendars" to out.toString())
    }

    fun readEvents(context: Context, fromMs: Long, toMs: Long, calendarIds: List<String>?): Map<String, Any?> {
        if (!hasRead(context)) return error("permission_denied", "未授权读取日历", mapOf("readGranted" to false))
        if (toMs <= fromMs) return error("bad_range", "时间范围无效")
        val out = JSONArray()
        try {
            val builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
            ContentUris.appendId(builder, fromMs)
            ContentUris.appendId(builder, toMs)
            val uri = builder.build()
            val projection = arrayOf(
                CalendarContract.Instances.EVENT_ID,
                CalendarContract.Instances.TITLE,
                CalendarContract.Instances.BEGIN,
                CalendarContract.Instances.END,
                CalendarContract.Instances.ALL_DAY,
                CalendarContract.Instances.EVENT_LOCATION,
                CalendarContract.Instances.CALENDAR_ID,
                CalendarContract.Instances.AVAILABILITY,
                CalendarContract.Instances.ORGANIZER,
                CalendarContract.Instances.RRULE,
                CalendarContract.Instances.DESCRIPTION,
                CalendarContract.Instances.DTSTART,
                CalendarContract.Instances.DTEND,
                CalendarContract.Instances.EVENT_TIMEZONE,
            )
            var selection: String? = null
            var selectionArgs: Array<String>? = null
            if (!calendarIds.isNullOrEmpty()) {
                selection = CalendarContract.Instances.CALENDAR_ID + " IN (" +
                    calendarIds.joinToString(",") { "?" } + ")"
                selectionArgs = calendarIds.toTypedArray()
            }
            context.contentResolver.query(uri, projection, selection, selectionArgs,
                "${CalendarContract.Instances.BEGIN} ASC")?.use { c ->
                while (c.moveToNext() && out.length() < 600) {
                    val eventId = c.getLong(0)
                    val calId = if (c.isNull(6)) 0L else c.getLong(6)
                    val begin = if (c.isNull(2)) 0L else c.getLong(2)
                    val end = if (c.isNull(3)) begin else c.getLong(3)
                    val availability = if (c.isNull(7)) CalendarContract.Events.AVAILABILITY_BUSY else c.getInt(7)
                    val title = c.getString(1)?.takeIf { it.isNotBlank() } ?: "（无标题）"
                    out.put(org.json.JSONObject()
                        .put("id", "cal_${calId}_${eventId}_${begin}")
                        .put("eventId", eventId.toString())
                        .put("calendarId", calId.toString())
                        .put("title", title)
                        .put("startAtMs", begin)
                        .put("endAtMs", if (end <= begin) begin + 30 * 60_000L else end)
                        .put("allDay", !c.isNull(4) && c.getInt(4) == 1)
                        .put("location", if (c.isNull(5)) null else c.getString(5))
                        .put("availability", if (availability == CalendarContract.Events.AVAILABILITY_FREE) "free" else "busy")
                        .put("organizer", if (c.isNull(8)) null else c.getString(8))
                        .put("rrule", if (c.isNull(9)) null else c.getString(9))
                        .put("description", if (c.isNull(10)) null else c.getString(10))
                        .put("dtstart", if (c.isNull(11)) begin else c.getLong(11))
                        .put("recurring", !c.isNull(9) && !c.getString(9).isNullOrBlank())
                        .put("timeZone", if (c.isNull(13)) null else c.getString(13))
                        .put("source", "device"))
                }
            }
        } catch (e: SecurityException) {
            return error("permission_denied", "读取日历被拒绝", mapOf("readGranted" to false))
        } catch (e: Throwable) {
            return error("calendar_read_failed", e.message ?: "读取系统日历失败")
        }
        return mapOf(
            "ok" to true, "events" to out.toString(), "source" to "device",
            "readAtMs" to System.currentTimeMillis(),
        )
    }

    private fun parseReminderMinutes(raw: Any?): List<Int> {
        val list = mutableListOf<Int>()
        if (raw is List<*>) {
            for (v in raw) {
                val n = (v as? Number)?.toInt() ?: continue
                if (n in 0..10080) list.add(n)
            }
        }
        return list.distinct().take(8)
    }

    private fun longArg(args: Map<*, *>, key: String): Long? =
        (args[key] as? Number)?.toLong()

    private fun stringArg(args: Map<*, *>, key: String, max: Int = 2000): String? =
        (args[key] as? String)?.trim()?.take(max)?.takeIf { it.isNotEmpty() }

    private fun normalizeRrule(raw: String?): String? =
        raw?.trim()?.takeIf { it.isNotEmpty() }?.uppercase()

    private fun normalizeText(raw: String?): String = raw?.trim().orEmpty()

    private fun normalizeAllDayRange(
        startMs: Long,
        endMs: Long,
        timeZoneId: String,
    ): Pair<Long, Long> {
        val tz = runCatching { TimeZone.getTimeZone(timeZoneId) }.getOrElse { TimeZone.getDefault() }
        fun utcMidnight(ms: Long): Long {
            val local = Calendar.getInstance(tz).apply { timeInMillis = ms }
            return Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
                clear()
                set(
                    local.get(Calendar.YEAR),
                    local.get(Calendar.MONTH),
                    local.get(Calendar.DAY_OF_MONTH),
                    0,
                    0,
                    0,
                )
            }.timeInMillis
        }
        val start = utcMidnight(startMs)
        var end = utcMidnight(endMs)
        if (end <= start) end = start + 24 * 60 * 60_000L
        return start to end
    }

    private fun durationValue(durationMs: Long): String {
        val seconds = (durationMs / 1000L).coerceAtLeast(1L)
        return if (seconds % 86400L == 0L) {
            "P${seconds / 86400L}D"
        } else {
            "P${seconds}S"
        }
    }

    private fun parseDurationMs(raw: String?, fallbackMs: Long): Long {
        val text = raw?.trim()?.uppercase().orEmpty()
        if (text.isEmpty()) return fallbackMs
        val m = Regex(
            "^P(?:(\\d+)W)?(?:(\\d+)D)?(?:T?(?:(\\d+)H)?(?:(\\d+)M)?(?:(\\d+)S)?)?$",
        ).matchEntire(text) ?: return fallbackMs
        val weeks = m.groupValues[1].toLongOrNull() ?: 0L
        val days = m.groupValues[2].toLongOrNull() ?: 0L
        val hours = m.groupValues[3].toLongOrNull() ?: 0L
        val minutes = m.groupValues[4].toLongOrNull() ?: 0L
        val seconds = m.groupValues[5].toLongOrNull() ?: 0L
        val total = ((((weeks * 7 + days) * 24 + hours) * 60 + minutes) * 60 + seconds) * 1000L
        return if (total > 0L) total else fallbackMs
    }

    private data class EventSnapshot(
        val id: Long,
        val title: String,
        val startAtMs: Long,
        val endAtMs: Long,
        val location: String,
        val allDay: Boolean,
        val calendarId: String,
        val organizer: String?,
        val rrule: String?,
        val duration: String?,
        val timeZone: String?,
        val status: Int,
        val deleted: Boolean,
    )

    private fun readSnapshot(context: Context, eventId: Long): EventSnapshot? {
        val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId)
        val projection = arrayOf(
            CalendarContract.Events._ID,
            CalendarContract.Events.TITLE,
            CalendarContract.Events.DTSTART,
            CalendarContract.Events.DTEND,
            CalendarContract.Events.EVENT_LOCATION,
            CalendarContract.Events.ALL_DAY,
            CalendarContract.Events.CALENDAR_ID,
            CalendarContract.Events.ORGANIZER,
            CalendarContract.Events.RRULE,
            CalendarContract.Events.DURATION,
            CalendarContract.Events.EVENT_TIMEZONE,
            CalendarContract.Events.STATUS,
            CalendarContract.Events.DELETED,
        )
        context.contentResolver.query(uri, projection, null, null, null)?.use { c ->
            if (!c.moveToFirst()) return null
            val start = if (c.isNull(2)) 0L else c.getLong(2)
            val explicitEnd = if (c.isNull(3)) 0L else c.getLong(3)
            val duration = if (c.isNull(9)) null else c.getString(9)
            val end = if (explicitEnd > start) {
                explicitEnd
            } else {
                start + parseDurationMs(duration, 30 * 60_000L)
            }
            return EventSnapshot(
                id = if (c.isNull(0)) eventId else c.getLong(0),
                title = if (c.isNull(1)) "" else c.getString(1),
                startAtMs = start,
                endAtMs = end,
                location = if (c.isNull(4)) "" else c.getString(4),
                allDay = !c.isNull(5) && c.getInt(5) == 1,
                calendarId = if (c.isNull(6)) "" else c.getLong(6).toString(),
                organizer = if (c.isNull(7)) null else c.getString(7),
                rrule = if (c.isNull(8)) null else c.getString(8),
                duration = duration,
                timeZone = if (c.isNull(10)) null else c.getString(10),
                status = if (c.isNull(11)) CalendarContract.Events.STATUS_CONFIRMED else c.getInt(11),
                deleted = !c.isNull(12) && c.getInt(12) == 1,
            )
        }
        return null
    }

    private fun attendeeCount(context: Context, eventId: Long): Int {
        return try {
            context.contentResolver.query(
                CalendarContract.Attendees.CONTENT_URI,
                arrayOf(CalendarContract.Attendees._ID),
                "${CalendarContract.Attendees.EVENT_ID} = ?",
                arrayOf(eventId.toString()),
                null,
            )?.use { c -> c.count } ?: 0
        } catch (_: Throwable) {
            0
        }
    }

    private fun expectedMismatch(
        args: Map<*, *>,
        snapshot: EventSnapshot,
    ): Map<String, Any?>? {
        val expectedTitle = args["expectedTitle"] as? String
        if (expectedTitle != null && normalizeText(expectedTitle) != normalizeText(snapshot.title)) {
            return error(
                "conflict",
                "事件标题已被外部修改，停止旧写入",
                mapOf(
                    "reason" to "external_change",
                    "currentTitle" to snapshot.title,
                    "currentStartAtMs" to snapshot.startAtMs,
                    "currentEndAtMs" to snapshot.endAtMs,
                    "currentLocation" to snapshot.location,
                ),
            )
        }
        val expectedStart = longArg(args, "expectedStartAtMs")
        if (expectedStart != null && kotlin.math.abs(snapshot.startAtMs - expectedStart) > 1000L) {
            return error(
                "conflict",
                "事件开始时间已被外部修改，停止旧写入",
                mapOf(
                    "reason" to "external_change",
                    "currentTitle" to snapshot.title,
                    "currentStartAtMs" to snapshot.startAtMs,
                    "currentEndAtMs" to snapshot.endAtMs,
                ),
            )
        }
        val expectedEnd = longArg(args, "expectedEndAtMs")
        if (expectedEnd != null && kotlin.math.abs(snapshot.endAtMs - expectedEnd) > 1000L) {
            return error(
                "conflict",
                "事件结束时间已被外部修改，停止旧写入",
                mapOf(
                    "reason" to "external_change",
                    "currentStartAtMs" to snapshot.startAtMs,
                    "currentEndAtMs" to snapshot.endAtMs,
                ),
            )
        }
        if (args.containsKey("expectedLocation")) {
            val expectedLocation = normalizeText(args["expectedLocation"] as? String)
            if (expectedLocation != normalizeText(snapshot.location)) {
                return error(
                    "conflict",
                    "事件地点已被外部修改，停止旧写入",
                    mapOf("reason" to "external_change", "currentLocation" to snapshot.location),
                )
            }
        }
        val expectedCalendarId = stringArg(args, "expectedCalendarId", 200)
        if (expectedCalendarId != null && expectedCalendarId != snapshot.calendarId) {
            return error(
                "conflict",
                "事件已移动到其他系统日历，停止旧写入",
                mapOf(
                    "reason" to "external_change",
                    "currentCalendarId" to snapshot.calendarId,
                ),
            )
        }
        if (args.containsKey("expectedRrule")) {
            val expectedRrule = normalizeRrule(args["expectedRrule"] as? String)
            if (expectedRrule != normalizeRrule(snapshot.rrule)) {
                return error(
                    "conflict",
                    "事件重复规则已被外部修改，停止旧写入",
                    mapOf(
                        "reason" to "external_change",
                        "currentRrule" to snapshot.rrule,
                    ),
                )
            }
        }
        return null
    }

    private fun readReminderMinutes(context: Context, eventId: Long): List<Int> {
        val out = mutableListOf<Int>()
        try {
            context.contentResolver.query(
                CalendarContract.Reminders.CONTENT_URI,
                arrayOf(CalendarContract.Reminders.MINUTES),
                "${CalendarContract.Reminders.EVENT_ID} = ?",
                arrayOf(eventId.toString()),
                null,
            )?.use { c ->
                while (c.moveToNext()) {
                    if (!c.isNull(0)) out.add(c.getInt(0))
                }
            }
        } catch (_: Throwable) {
            return emptyList()
        }
        return out.distinct().sorted()
    }

    private fun verifyEvent(context: Context, eventId: Long, expected: ContentValues): Map<String, Any?> {
        val snapshot = readSnapshot(context, eventId)
            ?: return mapOf("ok" to false, "reason" to "not_found")
        val expTitle = expected.getAsString(CalendarContract.Events.TITLE) ?: ""
        val expStart = expected.getAsLong(CalendarContract.Events.DTSTART) ?: 0L
        val expEnd = expected.getAsLong(CalendarContract.Events.DTEND) ?: expStart
        val expLoc = normalizeText(expected.getAsString(CalendarContract.Events.EVENT_LOCATION))
        val expAllDay = (expected.getAsInteger(CalendarContract.Events.ALL_DAY) ?: 0) == 1
        val expCalendarId = expected.getAsString(CalendarContract.Events.CALENDAR_ID)
        val hasRrule = expected.containsKey(CalendarContract.Events.RRULE)
        val expRrule = normalizeRrule(expected.getAsString(CalendarContract.Events.RRULE))
        val expDuration = expected.getAsString(CalendarContract.Events.DURATION)
        val expStatus = expected.getAsInteger(CalendarContract.Events.STATUS)
        val expectedReminders = expected.getAsString("__expected_reminders")
            ?.split(",")
            ?.mapNotNull { it.trim().toIntOrNull() }
            ?.distinct()
            ?.sorted()
        val endOk = if (!expRrule.isNullOrEmpty() && !expDuration.isNullOrEmpty()) {
            kotlin.math.abs(
                parseDurationMs(snapshot.duration, snapshot.endAtMs - snapshot.startAtMs) -
                    parseDurationMs(expDuration, expEnd - expStart),
            ) <= 1000L
        } else {
            kotlin.math.abs(snapshot.endAtMs - expEnd) <= 1000L
        }
        val remindersOk = expectedReminders == null ||
            readReminderMinutes(context, eventId) == expectedReminders
        val ok = normalizeText(snapshot.title) == normalizeText(expTitle) &&
            kotlin.math.abs(snapshot.startAtMs - expStart) <= 1000L &&
            endOk &&
            normalizeText(snapshot.location) == expLoc &&
            snapshot.allDay == expAllDay &&
            (expCalendarId == null || snapshot.calendarId == expCalendarId) &&
            (!hasRrule || normalizeRrule(snapshot.rrule) == expRrule) &&
            (expStatus == null || snapshot.status == expStatus) &&
            remindersOk &&
            !snapshot.deleted
        return mapOf(
            "ok" to ok,
            "eventId" to eventId.toString(),
            "title" to snapshot.title,
            "startAtMs" to snapshot.startAtMs,
            "endAtMs" to snapshot.endAtMs,
            "location" to snapshot.location,
            "allDay" to snapshot.allDay,
            "calendarId" to snapshot.calendarId,
            "rrule" to snapshot.rrule,
            "reminders" to readReminderMinutes(context, eventId),
            "reason" to if (ok) null else "readback_mismatch",
        )
    }

    private fun applyReminders(context: Context, eventId: Long, minutes: List<Int>): Boolean {
        return try {
            context.contentResolver.delete(
                CalendarContract.Reminders.CONTENT_URI,
                "${CalendarContract.Reminders.EVENT_ID} = ?", arrayOf(eventId.toString()),
            )
            for (m in minutes) {
                val values = ContentValues().apply {
                    put(CalendarContract.Reminders.EVENT_ID, eventId)
                    put(CalendarContract.Reminders.MINUTES, m)
                    put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
                }
                val inserted = context.contentResolver.insert(
                    CalendarContract.Reminders.CONTENT_URI,
                    values,
                ) ?: return false
                if (ContentUris.parseId(inserted) <= 0L) return false
            }
            true
        } catch (_: Throwable) { false }
    }

    private fun findExceptionId(
        context: Context,
        masterId: Long,
        occurrenceStartMs: Long,
    ): Long? {
        val selection = "${CalendarContract.Events.ORIGINAL_ID} = ? AND " +
            "${CalendarContract.Events.ORIGINAL_INSTANCE_TIME} = ?"
        context.contentResolver.query(
            CalendarContract.Events.CONTENT_URI,
            arrayOf(CalendarContract.Events._ID),
            selection,
            arrayOf(masterId.toString(), occurrenceStartMs.toString()),
            "${CalendarContract.Events._ID} DESC",
        )?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) return c.getLong(0)
        }
        return null
    }

    private fun buildBaseValues(
        context: Context,
        args: Map<*, *>,
        master: EventSnapshot,
    ): Pair<ContentValues, List<Int>>? {
        val title = stringArg(args, "title", 500).orEmpty()
        var start = longArg(args, "startAtMs") ?: 0L
        var end = longArg(args, "endAtMs") ?: 0L
        if (start <= 0L || end <= start || title.isEmpty()) return null
        val allDay = args["allDay"] == true
        val tz = stringArg(args, "timeZone", 100)
            ?: master.timeZone
            ?: TimeZone.getDefault().id
        if (allDay) {
            val range = normalizeAllDayRange(start, end, tz)
            start = range.first
            end = range.second
        }
        val location = normalizeText(args["location"] as? String).take(500)
        val description = normalizeText(args["description"] as? String).take(4000)
        val reminders = parseReminderMinutes(args["reminderMinutes"])
        val values = ContentValues().apply {
            put(CalendarContract.Events.TITLE, title)
            put(CalendarContract.Events.DTSTART, start)
            put(CalendarContract.Events.DTEND, end)
            put(CalendarContract.Events.ALL_DAY, if (allDay) 1 else 0)
            put(CalendarContract.Events.EVENT_TIMEZONE, if (allDay) "UTC" else tz)
            put(CalendarContract.Events.EVENT_END_TIMEZONE, if (allDay) "UTC" else tz)
            put(CalendarContract.Events.EVENT_LOCATION, location)
            put(CalendarContract.Events.DESCRIPTION, description)
            put(CalendarContract.Events.HAS_ALARM, if (reminders.isNotEmpty()) 1 else 0)
            put(CalendarContract.Events.STATUS, CalendarContract.Events.STATUS_CONFIRMED)
        }
        return values to reminders
    }

    private fun attachExpectedReminders(
        values: ContentValues,
        reminders: List<Int>,
    ): ContentValues {
        values.put(
            "__expected_reminders",
            reminders.distinct().sorted().joinToString(","),
        )
        return values
    }

    private fun writeOccurrence(
        context: Context,
        masterId: Long,
        occurrenceStartMs: Long,
        args: Map<*, *>,
        cancel: Boolean,
    ): Map<String, Any?> {
        val master = readSnapshot(context, masterId)
            ?: return error("conflict", "重复日程母事件已不存在")
        if (master.rrule.isNullOrBlank()) return error("bad_event", "母事件已不是重复日程")
        if (master.status == CalendarContract.Events.STATUS_CANCELED || master.deleted) {
            return error("conflict", "母事件已取消或删除")
        }
        if (occurrenceStartMs <= 0L) return error("bad_occurrence", "缺少要修改的单次开始时间")
        val existingId = findExceptionId(context, masterId, occurrenceStartMs)
        val values: ContentValues
        val reminders: List<Int>
        if (cancel) {
            val duration = master.endAtMs - master.startAtMs
            values = ContentValues().apply {
                put(CalendarContract.Events.CALENDAR_ID, master.calendarId.toLongOrNull() ?: 0L)
                put(CalendarContract.Events.ORIGINAL_ID, masterId)
                put(CalendarContract.Events.ORIGINAL_INSTANCE_TIME, occurrenceStartMs)
                put(CalendarContract.Events.STATUS, CalendarContract.Events.STATUS_CANCELED)
                put(CalendarContract.Events.TITLE, master.title)
                put(CalendarContract.Events.DTSTART, occurrenceStartMs)
                put(CalendarContract.Events.DTEND, occurrenceStartMs + duration)
                put(CalendarContract.Events.ALL_DAY, if (master.allDay) 1 else 0)
                put(
                    CalendarContract.Events.EVENT_TIMEZONE,
                    if (master.allDay) "UTC" else (master.timeZone ?: TimeZone.getDefault().id),
                )
                put(CalendarContract.Events.EVENT_LOCATION, master.location)
                put(CalendarContract.Events.HAS_ALARM, 0)
                put(CalendarContract.Events.DELETED, 0)
            }
            reminders = emptyList()
        } else {
            val built = buildBaseValues(context, args, master)
                ?: return error("bad_event", "日程标题或时间无效")
            values = built.first
            reminders = built.second
            values.put(
                CalendarContract.Events.CALENDAR_ID,
                master.calendarId.toLongOrNull() ?: 0L,
            )
            values.put(CalendarContract.Events.ORIGINAL_ID, masterId)
            values.put(CalendarContract.Events.ORIGINAL_INSTANCE_TIME, occurrenceStartMs)
            values.put(CalendarContract.Events.DELETED, 0)
            values.remove(CalendarContract.Events.RRULE)
        }
        val eventId = try {
            if (existingId != null) {
                val uri = ContentUris.withAppendedId(
                    CalendarContract.Events.CONTENT_URI,
                    existingId,
                )
                val changed = context.contentResolver.update(uri, values, null, null)
                if (changed <= 0) return error("failed", "单次例外更新未生效")
                existingId
            } else {
                val uri = context.contentResolver.insert(
                    CalendarContract.Events.CONTENT_URI,
                    values,
                ) ?: return error("failed", "单次例外写入未返回记录")
                ContentUris.parseId(uri)
            }
        } catch (e: SecurityException) {
            return error("permission_denied", "写入单次例外被拒绝")
        } catch (e: Throwable) {
            return error("write_failed", e.message ?: "写入单次例外失败")
        }
        if (!applyReminders(context, eventId, reminders)) {
            return error(
                "verified_failed",
                "单次例外已写入，但系统提醒写入失败，未报告已保存",
                mapOf("eventId" to eventId.toString()),
            )
        }
        val expected = ContentValues(values)
        attachExpectedReminders(expected, reminders)
        val verified = verifyEvent(context, eventId, expected)
        if (verified["ok"] != true) {
            return error(
                "verified_failed",
                "单次例外回读校验失败，未报告已保存",
                mapOf(
                    "verified" to verified,
                    "exceptionEventId" to eventId.toString(),
                    "masterEventId" to masterId.toString(),
                ),
            )
        }
        return mapOf(
            "ok" to true,
            "status" to if (cancel) "deleted" else "saved",
            "eventId" to (if (cancel) masterId else eventId).toString(),
            "exceptionEventId" to eventId.toString(),
            "masterEventId" to masterId.toString(),
            "occurrenceStartAtMs" to occurrenceStartMs,
            "recurring" to true,
            "verified" to verified,
        )
    }

    fun writeEvent(context: Context, args: Map<*, *>): Map<String, Any?> {
        if (!hasRead(context) || !hasWrite(context)) {
            return error("permission_denied", "未授权写入系统日历", mapOf("readGranted" to hasRead(context), "writeGranted" to hasWrite(context)))
        }
        val action = (args["action"] as? String) ?: "create"
        if (action == "delete") {
            val rawId = (args["eventId"] as? String)?.toLongOrNull()
                ?: return error("bad_event", "缺少系统日历事件编号")
            val snapshot = readSnapshot(context, rawId)
                ?: return error("conflict", "事件已不存在")
            expectedMismatch(args, snapshot)?.let { return it }
            val recurring = !snapshot.rrule.isNullOrBlank()
            val wholeSeries = args["wholeSeries"] == true
            val confirmedSingle = args["confirmedSingle"] == true
            if (recurring && !wholeSeries && !confirmedSingle) {
                return error(
                    "requires_confirmation",
                    "这是重复日程，请确认删除本次还是整个系列",
                    mapOf("reason" to "recurring_series"),
                )
            }
            if (attendeeCount(context, rawId) > 0 && args["confirmedShared"] != true) {
                return error(
                    "requires_confirmation",
                    "这是多人邀请，确认后才能删除",
                    mapOf("reason" to "shared_invite"),
                )
            }
            if (recurring && !wholeSeries) {
                val occurrenceStartMs = longArg(args, "occurrenceStartAtMs")
                    ?: return error("bad_occurrence", "缺少要取消的单次开始时间")
                return writeOccurrence(
                    context,
                    rawId,
                    occurrenceStartMs,
                    args,
                    cancel = true,
                )
            }
            try {
                // Remove detached exceptions first so deleting a series does not
                // leave orphaned system-calendar rows.
                context.contentResolver.delete(
                    CalendarContract.Events.CONTENT_URI,
                    "${CalendarContract.Events.ORIGINAL_ID} = ?",
                    arrayOf(rawId.toString()),
                )
                val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, rawId)
                val deleted = context.contentResolver.delete(uri, null, null)
                if (deleted <= 0) return error("failed", "删除未生效", mapOf("deleted" to deleted))
                val stillThere = readSnapshot(context, rawId)
                if (stillThere != null && !stillThere.deleted) {
                    return error("verified_failed", "系统日历删除后仍可读回，未报告成功")
                }
                return mapOf(
                    "ok" to true,
                    "status" to "deleted",
                    "eventId" to rawId.toString(),
                    "deleted" to deleted,
                    "recurring" to recurring,
                )
            } catch (e: SecurityException) {
                return error("permission_denied", "删除系统日程被拒绝")
            } catch (e: Throwable) {
                return error("delete_failed", e.message ?: "删除系统日程失败")
            }
        }
        val rawStart = longArg(args, "startAtMs") ?: 0L
        val rawEnd = longArg(args, "endAtMs") ?: 0L
        val title = stringArg(args, "title", 500).orEmpty()
        if (rawStart <= 0L || rawEnd <= rawStart || title.isEmpty()) {
            return error("bad_event", "日程标题或时间无效")
        }
        val calendarId = (args["calendarId"] as? String)?.toLongOrNull()
        val allDay = args["allDay"] == true
        val tz = (args["timeZone"] as? String)?.takeIf { it.isNotBlank() }
            ?: TimeZone.getDefault().id
        val location = normalizeText(args["location"] as? String).take(500)
        val description = normalizeText(args["description"] as? String).take(4000)
        val reminderMinutes = parseReminderMinutes(args["reminderMinutes"])
        val normalizedRrule = normalizeRrule(args["rrule"] as? String)
        var start = rawStart
        var end = rawEnd
        if (allDay) {
            val range = normalizeAllDayRange(start, end, tz)
            start = range.first
            end = range.second
        }
        val values = ContentValues().apply {
            put(CalendarContract.Events.TITLE, title)
            put(CalendarContract.Events.DTSTART, start)
            put(CalendarContract.Events.DTEND, end)
            put(CalendarContract.Events.ALL_DAY, if (allDay) 1 else 0)
            put(CalendarContract.Events.EVENT_TIMEZONE, if (allDay) "UTC" else tz)
            put(CalendarContract.Events.EVENT_END_TIMEZONE, if (allDay) "UTC" else tz)
            put(CalendarContract.Events.EVENT_LOCATION, location)
            put(CalendarContract.Events.DESCRIPTION, description)
            put(CalendarContract.Events.HAS_ALARM, if (reminderMinutes.isNotEmpty()) 1 else 0)
            put(CalendarContract.Events.STATUS, CalendarContract.Events.STATUS_CONFIRMED)
            if (!normalizedRrule.isNullOrEmpty()) {
                put(CalendarContract.Events.RRULE, normalizedRrule)
                put(CalendarContract.Events.DURATION, durationValue(end - start))
            } else {
                putNull(CalendarContract.Events.RRULE)
                putNull(CalendarContract.Events.DURATION)
            }
        }
        try {
            if (action == "create") {
                if (calendarId == null) return error("bad_event", "请选择系统日历")
                values.put(CalendarContract.Events.CALENDAR_ID, calendarId)
                val uri = context.contentResolver.insert(CalendarContract.Events.CONTENT_URI, values)
                    ?: return error("failed", "写入系统日历未返回记录")
                val eventId = ContentUris.parseId(uri)
                if (!applyReminders(context, eventId, reminderMinutes)) {
                    runCatching { context.contentResolver.delete(uri, null, null) }
                    return error("verified_failed", "系统提醒写入失败，未报告已保存")
                }
                val expected = ContentValues(values)
                attachExpectedReminders(expected, reminderMinutes)
                val verified = verifyEvent(context, eventId, expected)
                if (verified["ok"] != true) {
                    runCatching { context.contentResolver.delete(uri, null, null) }
                    return error("verified_failed", "系统日历回读校验失败，未报告已保存", mapOf("verified" to verified))
                }
                return mapOf("ok" to true, "status" to "saved", "eventId" to eventId.toString(), "verified" to verified)
            }
            if (action == "update") {
                val rawId = (args["eventId"] as? String)?.toLongOrNull()
                    ?: return error("bad_event", "缺少系统日历事件编号")
                val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, rawId)
                val existing = readSnapshot(context, rawId)
                    ?: return error("conflict", "事件已不存在")
                expectedMismatch(args, existing)?.let { return it }
                val existingRecurring = !existing.rrule.isNullOrBlank()
                val wholeSeries = args["wholeSeries"] == true
                val confirmedSingle = args["confirmedSingle"] == true
                if (existingRecurring && !wholeSeries && !confirmedSingle) {
                    return error("requires_confirmation", "这是重复日程，请确认是只改本次还是整个系列",
                        mapOf("reason" to "recurring_series"))
                }
                if (attendeeCount(context, rawId) > 0 && args["confirmedShared"] != true) {
                    return error("requires_confirmation", "这是多人邀请，请确认后再修改",
                        mapOf("reason" to "shared_invite"))
                }
                if (existingRecurring && !wholeSeries) {
                    val occurrenceStartMs = longArg(args, "occurrenceStartAtMs")
                        ?: return error("bad_occurrence", "缺少要修改的单次原开始时间")
                    return writeOccurrence(
                        context,
                        rawId,
                        occurrenceStartMs,
                        args,
                        cancel = false,
                    )
                }
                val updated = context.contentResolver.update(uri, values, null, null)
                if (updated <= 0) return error("failed", "更新系统日历未生效")
                if (!applyReminders(context, rawId, reminderMinutes)) {
                    return error("verified_failed", "系统提醒更新失败，未报告已保存")
                }
                val expected = ContentValues(values)
                expected.put(
                    CalendarContract.Events.CALENDAR_ID,
                    existing.calendarId.toLongOrNull() ?: calendarId ?: 0L,
                )
                attachExpectedReminders(expected, reminderMinutes)
                val verified = verifyEvent(context, rawId, expected)
                if (verified["ok"] != true) {
                    return error("verified_failed", "系统日历回读校验失败，未报告已保存", mapOf("verified" to verified))
                }
                return mapOf(
                    "ok" to true,
                    "status" to "saved",
                    "eventId" to rawId.toString(),
                    "verified" to verified,
                    "recurring" to !normalizedRrule.isNullOrEmpty(),
                )
            }
            return error("bad_action", "未知日历操作")
        } catch (e: SecurityException) {
            return error("permission_denied", "写入系统日历被拒绝")
        } catch (e: Throwable) {
            return error("write_failed", e.message ?: "写入系统日历失败")
        }
    }
}
