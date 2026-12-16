package com.openmausbot.android

import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.net.Socket

/**
 * Milestone 12 Part 4: app-side client for [ShellDisplayDaemon].
 *
 * Creates (or reuses) the controlled VirtualDisplay by launching the daemon
 * through [AdbShellManager]'s paired shell (`CLASSPATH=<apk> app_process ...`),
 * then talks to its token-authenticated loopback socket. Daemon coordinates
 * persist in `filesDir/vdisplay.json` so every process (harness bridge,
 * Control Center, the viewer activity) can reach the same display.
 */
object ShellDisplayClient {

    private const val STATE_FILE = "vdisplay.json"

    fun stateFile(context: android.content.Context): File = File(context.filesDir, STATE_FILE)

    fun readState(context: android.content.Context): JSONObject? = try {
        val raw = stateFile(context).readText()
        if (raw.isBlank()) null else JSONObject(raw)
    } catch (_: Throwable) {
        null
    }

    fun activeDisplayId(context: android.content.Context): Int {
        return try {
            readState(context)?.optInt("displayId", -1) ?: -1
        } catch (_: Throwable) {
            -1
        }
    }

    @Volatile private var cachedState: JSONObject? = null

    private fun cache(state: JSONObject?) {
        cachedState = state
    }

    /**
     * Creates (or reuses) a controlled VirtualDisplay. Returns a state JSON:
     * {displayId, width, height, dpi, port, token, apkPath}.
     */
    fun create(context: android.content.Context, width: Int, height: Int, dpi: Int): JSONObject {
        synchronized(this) {
            val existing = readState(context)
            if (existing != null && existing.optInt("displayId", -1) > 0) {
                val status = status(context, existing)
                if (status.startsWith("OK")) {
                    cache(existing)
                    return existing
                }
            }

            val adb = AdbShellManager.get(context)
            if (!adb.paired()) {
                throw IllegalStateException("Wireless debugging is not paired yet. Pair first in the Control Center.")
            }
            if (!adb.isConnected()) {
                // Auto-reconnect: discover the TLS connect service, fall back to
                // the last known port.
                val lastPort = existing?.optInt("port", 0) ?: 0
                val discovered = try {
                    adb.discoverConnect(4_000)
                } catch (_: Throwable) {
                    null
                }
                val ok = when {
                    discovered != null -> adb.connectTo(discovered.second)
                    lastPort > 0 -> adb.connectTo(lastPort)
                    else -> false
                }
                if (!ok) {
                    throw IllegalStateException("Wireless debugging is not connected. Reconnect from the Control Center (or enable it in Developer options).")
                }
            }

            // Fresh token + port per daemon run.
            val token = java.security.SecureRandom().let { random ->
                ByteArray(16).also(random::nextBytes).joinToString("") { "%02x".format(it) }
            }
            val port = freePort()
            val apkPath = context.applicationInfo.sourceDir
            val cmd = "CLASSPATH=$apkPath app_process / com.openmausbot.android.ShellDisplayDaemon " +
                "--port=$port --token=$token --w=$width --h=$height --dpi=$dpi"
            adb.startDetached(cmd)

            // Wait for the daemon's loopback socket to answer.
            val deadline = System.currentTimeMillis() + 8_000
            var displayId = -1
            while (System.currentTimeMillis() < deadline) {
                try {
                    Socket("127.0.0.1", port).use { socket ->
                        socket.soTimeout = 4_000
                        val output = socket.getOutputStream()
                        writeLine(output, "auth $token")
                        writeLine(output, "status")
                        val reply = readLine(BufferedInputStream(socket.getInputStream()))
                        if (reply != null && reply.startsWith("OK displayId=")) {
                            displayId = reply.substringAfter("displayId=").substringBefore(' ').toIntOrNull() ?: -1
                        }
                    }
                } catch (_: Throwable) {
                }
                if (displayId > 0) break
                try {
                    Thread.sleep(200)
                } catch (_: InterruptedException) {
                    break
                }
            }
            if (displayId <= 0) {
                throw IllegalStateException("ShellDisplayDaemon did not report a virtual display (it may have died; check `adb shell logcat -s ShellDisplayDaemon`).")
            }

            val state = JSONObject()
                .put("displayId", displayId)
                .put("width", width)
                .put("height", height)
                .put("dpi", dpi)
                .put("port", port)
                .put("token", token)
                .put("apkPath", apkPath)
                .put("createdAt", System.currentTimeMillis())
            stateFile(context).writeText(state.toString())
            cache(state)
            return state
        }
    }

    /** Sends one command to the daemon; returns its reply line (payload after binary responses is handled by the caller). */
    fun command(context: android.content.Context, command: String, timeoutMs: Int = 8_000): String {
        val state = readState(context) ?: throw IllegalStateException("No virtual display is active.")
        val port = state.optInt("port", 0)
        val token = state.optString("token")
        if (port <= 0 || token.isBlank()) throw IllegalStateException("No virtual display is active.")
        return Socket("127.0.0.1", port).use { socket ->
            socket.soTimeout = timeoutMs
            val output = socket.getOutputStream()
            writeLine(output, "auth $token")
            writeLine(output, command)
            readLine(BufferedInputStream(socket.getInputStream())) ?: "ERR no reply"
        }
    }

    /** Screenshot: returns PNG bytes from the daemon. */
    fun screenshotPng(context: android.content.Context): ByteArray? {
        val state = readState(context) ?: throw IllegalStateException("No virtual display is active.")
        val port = state.optInt("port", 0)
        val token = state.optString("token")
        if (port <= 0 || token.isBlank()) throw IllegalStateException("No virtual display is active.")
        Socket("127.0.0.1", port).use { socket ->
            socket.soTimeout = 15_000
            val output = socket.getOutputStream()
            writeLine(output, "auth $token")
            writeLine(output, "screenshot")
            val input = BufferedInputStream(socket.getInputStream())
            val header = readLine(input) ?: return null
            if (!header.startsWith("PNG ")) return null
            val length = header.substring(4).trim().toIntOrNull() ?: return null
            val bytes = ByteArray(length)
            var offset = 0
            while (offset < length) {
                val read = input.read(bytes, offset, length - offset)
                if (read < 0) break
                offset += read
            }
            return if (offset == length) bytes else null
        }
    }

    fun close(context: android.content.Context) {
        try {
            command(context, "close", 5_000)
        } catch (_: Throwable) {
        }
        stateFile(context).delete()
        cache(null)
    }

    /** Probes the daemon; "OK displayId=N ..." when alive. */
    fun status(context: android.content.Context, state: JSONObject): String = try {
        command(context, "status", 3_000)
    } catch (t: Throwable) {
        "ERR ${t.message ?: t.javaClass.simpleName}"
    }

    private fun freePort(): Int {
        java.net.ServerSocket(0, 1, java.net.InetAddress.getByName("127.0.0.1")).use { socket ->
            return socket.localPort
        }
    }

    private fun writeLine(output: java.io.OutputStream, line: String) {
        output.write("$line\n".toByteArray(Charsets.UTF_8))
        output.flush()
    }

    private fun readLine(input: BufferedInputStream): String? {
        val buffer = StringBuilder()
        while (buffer.length < 16 * 1024) {
            val value = input.read()
            if (value < 0) return if (buffer.isEmpty()) null else buffer.toString()
            if (value == '\n'.code) return buffer.toString()
            buffer.append(value.toChar())
        }
        return buffer.toString()
    }
}
