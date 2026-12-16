package com.openmausbot.android

import android.app.Notification
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.app.RemoteInput
import android.graphics.drawable.Icon
import org.json.JSONObject

/**
 * Milestone 12 Part 4: the pairing quick-reply receiver.
 *
 * System Developer options -> Wireless debugging shows a 6-digit pairing
 * code; the person can either type it into the Control Center dialog or reply
 * "<port> <code>" (or just the code, when discovery finds the port) straight
 * from the notification shade via [postNotification]'s RemoteInput action.
 */
class AdbPairReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_PAIR_REPLY) return
        val bundle = RemoteInput.getResultsFromIntent(intent) ?: return
        val reply = bundle.getCharSequence(KEY_CODE)?.toString()?.trim().orEmpty()
        if (reply.isBlank()) return
        val appContext = context.applicationContext
        // Pairing runs on a worker thread; results come back as notifications.
        Thread({
            try {
                val adb = AdbShellManager.get(appContext)
                var port = reply.substringBefore(' ').filter { it.isDigit() }.toIntOrNull() ?: 0
                var code = reply.filter { it.isDigit() }
                if (reply.contains(':')) {
                    port = reply.substringBefore(':').filter { it.isDigit() }.toIntOrNull() ?: 0
                    code = reply.substringAfter(':').filter { it.isDigit() }
                }
                if (port <= 0) {
                    val discovered = adb.discoverPairing(6_000)
                    port = discovered?.second ?: 0
                }
                if (port <= 0 || code.length != 6) {
                    result(appContext, false, "Pairing needs the port and the 6-digit code.")
                    return@Thread
                }
                adb.pairWith("127.0.0.1", port, code)
                val connected = try {
                    adb.connectTo(port)
                } catch (t: Throwable) {
                    false
                }
                result(appContext, true, if (connected) "Paired and connected (virtual display ready)." else "Paired (reconnect when Wireless debugging is on).")
            } catch (t: Throwable) {
                result(appContext, false, t.message ?: t.javaClass.simpleName)
            }
        }, "omb-adb-pair").start()
    }

    private fun result(context: Context, ok: Boolean, message: String) {
        try {
            val manager = context.getSystemService(android.app.NotificationManager::class.java)
            val notification = Notification.Builder(context, NotificationHelper.HARNESS_CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_harness)
                .setContentTitle(if (ok) "Wireless debugging" else "Pairing failed")
                .setContentText(message)
                .setStyle(Notification.BigTextStyle().bigText(message))
                .build()
            manager?.notify(NOTIFICATION_ID, notification)
        } catch (_: Throwable) {
        }
    }

    companion object {
        const val ACTION_PAIR_REPLY = "com.openmausbot.android.action.ADB_PAIR_REPLY"
        const val KEY_CODE = "adb_pair_code"
        private const val NOTIFICATION_ID = 4202

        /**
         * Posts the actionable "Pair Wireless Debugging" notification with a
         * RemoteInput quick reply, so the code can be entered while the
         * Wireless debugging screen is open on the main display.
         */
        fun postNotification(context: Context) {
            try {
                val remoteInput = RemoteInput.Builder(KEY_CODE)
                    .setLabel("Type <port>:<6-digit code>")
                    .build()
                val replyIntent = Intent(context, AdbPairReceiver::class.java).setAction(ACTION_PAIR_REPLY)
                val replyPending = PendingIntent.getBroadcast(
                    context,
                    4201,
                    replyIntent,
                    PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                val action = Notification.Action.Builder(
                    Icon.createWithResource(context, R.drawable.ic_stat_harness),
                    "Pair",
                    replyPending,
                ).addRemoteInput(remoteInput).build()
                val notification = Notification.Builder(context, NotificationHelper.HARNESS_CHANNEL)
                    .setSmallIcon(R.drawable.ic_stat_harness)
                    .setContentTitle("Pair Wireless Debugging Virtual Display")
                    .setContentText(
                        "While System Developer options shows the pairing code, reply here with <port>:<code> (or just the code).",
                    )
                    .setStyle(
                        Notification.BigTextStyle().bigText(
                            "While System Developer options shows the pairing code, reply here with <port>:<code> (or just the code, and this app discovers the port itself).",
                        ),
                    )
                    .addAction(action)
                    .build()
                context.getSystemService(android.app.NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification)
            } catch (t: Throwable) {
                android.util.Log.w("OMB-AdbPair", "pairing notification failed", t)
            }
        }

        /** Parse helper reused by the Control Center dialog. */
        fun parsePairEntry(entry: String): JSONObject {
            var port = entry.substringBefore(' ').substringBefore(':').filter { it.isDigit() }.toIntOrNull() ?: 0
            val code = entry.filter { it.isDigit() }
            if (entry.contains(':')) {
                port = entry.substringBefore(':').filter { it.isDigit() }.toIntOrNull() ?: 0
            }
            return JSONObject().put("port", port).put("code", code)
        }
    }
}
