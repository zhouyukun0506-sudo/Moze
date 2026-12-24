package com.openmausbot.android.feature.flutter

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Receives F6 reminder alarms and boot/timezone rescheduling broadcasts. */
class MozeReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            MozeReminderScheduler.ACTION_FIRE_REMINDER -> {
                MozeReminderScheduler.handleFiredIntent(context, intent)
            }
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED -> {
                MozeReminderScheduler.rescheduleAll(context)
            }
        }
    }
}
