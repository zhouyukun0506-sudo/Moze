package com.openmausbot.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings

/**
 * The phone-control accessibility service is easy to lose (Android kills it,
 * the person toggles it off, a battery optimizer disables it) and getting it
 * back means walking through system settings. This exposes a status probe plus
 * a deep link straight to this app's service page, and nudges with a
 * notification that opens that page in one tap.
 */
object AccessibilityShortcut {
    private const val CHANNEL = "accessibility"
    private const val NOTIFICATION_ID = 4711
    private var notifiedThisLaunch = false

    private fun component(context: Context): ComponentName =
        ComponentName(context, MausBotAccessibilityService::class.java)

    fun isEnabled(context: Context): Boolean {
        val flat = component(context).flattenToString()
        val short = component(context).flattenToShortString()
        val enabled = try {
            Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            )
        } catch (_: Throwable) {
            null
        } ?: return false
        return enabled.split(':').any { it.equals(flat, true) || it.equals(short, true) }
    }

    /** Settings page for exactly this service, so the person only flips one switch. */
    fun settingsIntent(context: Context): Intent {
        val service = MausBotAccessibilityService::class.java.name
        // The per-service page is a platform action without a public constant
        // (android-35/36 SDK only exposes ACTION_ACCESSIBILITY_SETTINGS).
        val intent = Intent("android.settings.ACCESSIBILITY_DETAILS_SETTINGS")
        intent.data = Uri.parse("package:" + context.packageName + "/" + service)
        return intent
    }

    fun openSettings(context: Context) {
        val attempts = listOf(
            settingsIntent(context),
            Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS),
        )
        for (base in attempts) {
            try {
                context.startActivity(base.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return
            } catch (_: Throwable) {
                // Try the next, more general, screen.
            }
        }
    }

    /** One low-key nudge per app launch while the service is off. */
    fun notifyIfDisabled(context: Context) {
        if (isEnabled(context)) {
            cancel(context)
            return
        }
        if (notifiedThisLaunch) return
        notifiedThisLaunch = true
        if (!NotificationHelper.notificationsAllowed(context)) return
        ensureChannel(context)
        val pending = PendingIntent.getActivity(
            context,
            NOTIFICATION_ID,
            settingsIntent(context).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_harness)
            .setContentTitle("无障碍服务已关闭")
            .setContentText("手机控制暂时用不了，点这里一键回到开关页")
            .setAutoCancel(true)
            .setContentIntent(pending)
        try {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            manager.notify(NOTIFICATION_ID, builder.build())
        } catch (_: Throwable) {
        }
    }

    private fun cancel(context: Context) {
        try {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            manager.cancel(NOTIFICATION_ID)
        } catch (_: Throwable) {
        }
    }

    private fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL) != null) return
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL,
                "无障碍服务",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "无障碍服务被关闭时提醒你回到开关页"
                setShowBadge(false)
            },
        )
    }
}
