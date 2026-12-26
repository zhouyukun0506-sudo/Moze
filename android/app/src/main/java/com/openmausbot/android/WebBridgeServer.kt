package com.openmausbot.android

import android.util.Log
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import java.util.concurrent.Executors

/**
 * The loopback half of the Milestone 12 in-app virtual browser.
 *
 * The `:harness` process owns Android actions but NOT the Android WebView
 * (WebView lives in `:app` with MainActivity). This server runs in `:app`,
 * listens on 127.0.0.1 only, authenticates every call with a per-boot bearer
 * token and exposes the virtual browser tools. Its descriptor is written to
 * `filesDir/web-bridge.json` ({port, token, pid}, owner-only 0600) — the exact
 * same security model as device-bridge.json.
 *
 * [DeviceBridgeServer] (in :harness) forwards every `android_web_*` MCP tool
 * to this bridge over the loopback, so agents get one tool namespace while
 * the WebView never has to leave the app process.
 */
class WebBridgeServer private constructor(internal val context: android.content.Context) {

    private val random = SecureRandom()
    private val token = ByteArray(32).also(random::nextBytes).joinToString("") { "%02x".format(it) }
    private val io = Executors.newCachedThreadPool { runnable -> Thread(runnable, "omb-web-bridge") }
    private var socket: ServerSocket? = null

    @Volatile private var port: Int = 0

    fun start() {
        if (socket != null) return
        val server = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
        socket = server
        port = server.localPort
        writeDescriptor()
        io.execute { acceptLoop(server) }
    }

    fun stop() {
        try {
            socket?.close()
        } catch (_: Throwable) {
        }
        socket = null
        io.shutdownNow()
    }

    private fun writeDescriptor() {
        val file = File(context.filesDir, WEB_BRIDGE_FILE)
        var temp: File? = null
        try {
            file.parentFile?.mkdirs()
            val staged = File.createTempFile("${file.name}.", ".tmp", file.parentFile)
            temp = staged
            // Enforce 0600 BEFORE writing the bearer token to avoid a TOCTOU window.
            try {
                android.system.Os.chmod(staged.absolutePath, 0x180)
            } catch (_: Throwable) {
                staged.setReadable(false, false)
                staged.setReadable(true, true)
                staged.setWritable(false, false)
                staged.setWritable(true, true)
            }
            staged.writeText(
                JSONObject()
                    .put("port", port)
                    .put("token", token)
                    .put("pid", android.os.Process.myPid())
                    .toString(),
            )
            try {
                java.nio.file.Files.move(
                    staged.toPath(),
                    file.toPath(),
                    java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                    java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                )
            } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
                java.nio.file.Files.move(
                    staged.toPath(),
                    file.toPath(),
                    java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                )
            }
            temp = null
        } catch (t: Throwable) {
            Log.w(TAG, "cannot write the web bridge descriptor", t)
        } finally {
            try {
                temp?.delete()
            } catch (_: Throwable) {
            }
        }
    }

    private fun acceptLoop(server: ServerSocket) {
        while (!server.isClosed) {
            try {
                val client = server.accept()
                io.execute { serve(client) }
            } catch (_: Throwable) {
                if (server.isClosed) return
            }
        }
    }

    private fun serve(client: Socket) {
        client.use { connection ->
            connection.soTimeout = 130_000
            val input = BufferedInputStream(connection.getInputStream())
            val head = readHead(input) ?: return@use
            val lines = head.split("\r\n")
            val requestLine = lines.firstOrNull()?.split(" ") ?: return@use
            if (requestLine.size < 2) return@use
            val method = requestLine[0]
            val pathName = requestLine[1].substringBefore('?')
            val headers = lines.drop(1).mapNotNull { line ->
                val index = line.indexOf(':')
                if (index <= 0) null else line.substring(0, index).trim().lowercase() to line.substring(index + 1).trim()
            }.toMap()
            val length = headers["content-length"]?.toIntOrNull() ?: 0
            val body = if (length > 0) readBody(input, length) else ""
            val authorization = headers["authorization"] ?: ""

            if (pathName == "/health") {
                respond(connection.getOutputStream(), 200, JSONObject().put("ok", true).put("port", port).toString())
                return@use
            }
            if (pathName != "/call" || method != "POST") {
                respond(connection.getOutputStream(), 404, JSONObject().put("error", "not found").toString())
                return@use
            }
            val expected = "Bearer $token".toByteArray(Charsets.UTF_8)
            val presented = authorization.toByteArray(Charsets.UTF_8)
            if (!java.security.MessageDigest.isEqual(presented, expected)) {
                respond(connection.getOutputStream(), 401, JSONObject().put("error", "unauthorized").toString())
                return@use
            }
            val request = try {
                JSONObject(body)
            } catch (_: Throwable) {
                respond(connection.getOutputStream(), 400, JSONObject().put("error", "invalid JSON").toString())
                return@use
            }
            val tool = request.optString("tool")
            val args = request.optJSONObject("args") ?: JSONObject()
            val response = try {
                val result = dispatch(tool, args)
                JSONObject().put("ok", true).put("result", result)
            } catch (t: Throwable) {
                JSONObject().put("ok", false).put("error", t.message ?: t.javaClass.simpleName)
            }
            respond(connection.getOutputStream(), 200, response.toString())
        }
    }

    private fun dispatch(tool: String, args: JSONObject): JSONObject {
        return when (tool) {
            // Off-screen, agent-only browser (VirtualWebController).
            "android_web_open", "android_web_state", "android_web_act", "android_web_takeover" -> {
                VirtualWebController.ensureContext(context)
                when (tool) {
                    "android_web_open" -> VirtualWebController.open(args)
                    "android_web_state" -> VirtualWebController.state(args)
                    "android_web_act" -> VirtualWebController.act(args)
                    else -> VirtualWebController.takeover(args)
                }
            }
            // Browser v2: the visible native browser the person can see. The
            // activity lives in this process, so the bridge is a direct call.
            "android_browser_open" -> BrowserBridge.open(
                if (args.has("url")) args.optString("url") else null,
                args,
            )
            "android_browser_state" -> {
                val state = BrowserBridge.stateWithText()
                if (args.optBoolean("screenshot", false)) {
                    val shot = BrowserBridge.screenshot()
                    state.put("screenshotResult", shot)
                    val details = shot.optJSONObject("screenshot")
                    if (details != null) state.put("screenshot", details)
                }
                if (args.optBoolean("includeText", true) == false) state.put("text", "")
                state
            }
            "android_browser_act" -> browserAct(args)
            "android_browser_screenshot" -> BrowserBridge.screenshot()
            else -> throw IllegalArgumentException("Unknown web bridge tool: $tool")
        }
    }

    /**
     * One entry point for every agent action on the visible browser. All of it
     * maps onto the same `window.ogb.browser` operations the page uses, so the
     * agent and the person drive one surface.
     */
    private fun browserAct(args: JSONObject): JSONObject {
        val action = args.optString("action").trim().lowercase()
        val result = when (action) {
            "navigate", "open" -> {
                val url = args.optString("url").trim()
                if (url.isBlank()) {
                    BrowserBridge.open(null, args)
                } else if (args.optBoolean("newTab", false)) {
                    BrowserBridge.tabNew(url)
                } else if (BrowserBridge.current() == null) {
                    BrowserBridge.open(url, args)
                } else {
                    BrowserBridge.navigate(url)
                }
            }
            "back" -> BrowserBridge.back()
            "forward" -> BrowserBridge.forward()
            "reload" -> BrowserBridge.reload()
            "home" -> BrowserBridge.home()
            "close" -> BrowserBridge.close()
            "tab_new", "tabnew" -> BrowserBridge.tabNew(args.optString("url").takeIf { it.isNotBlank() })
            "tab_close", "tabclose" -> BrowserBridge.tabClose(args.optString("tabId").takeIf { it.isNotBlank() })
            "tab_select", "tabselect" -> BrowserBridge.tabSelect(args.optString("tabId").takeIf { it.isNotBlank() })
            "find" -> {
                if (args.optBoolean("clear", false)) BrowserBridge.clearFind() else BrowserBridge.find(args.optString("text"))
            }
            "find_next" -> BrowserBridge.findNext(true)
            "find_prev" -> BrowserBridge.findNext(false)
            "clear_find" -> BrowserBridge.clearFind()
            "share" -> BrowserBridge.share()
            "zoom" -> BrowserBridge.zoom(
                if (args.has("percent")) args.optInt("percent") else null,
                if (args.has("delta")) args.optInt("delta") else null,
            )
            "user_agent", "useragent", "desktop_site" -> {
                val mode = args.optString("mode").ifBlank {
                    if (args.optBoolean("desktop", true)) "desktop" else "mobile"
                }
                BrowserBridge.userAgent(mode)
            }
            "eval", "evaluate" -> BrowserBridge.evaluate(args.optString("script"))
            "screenshot" -> BrowserBridge.screenshot()
            "state" -> BrowserBridge.stateWithText()
            else -> BrowserBridge.command(args)
        }
        return result
    }

    // -------------------------------------------------------------- plumbing

    private fun readHead(input: BufferedInputStream): String? {
        val buffer = StringBuilder()
        var previous3 = -1
        var previous2 = -1
        var previous1 = -1
        while (buffer.length < 64 * 1024) {
            val value = input.read()
            if (value < 0) return null
            buffer.append(value.toChar())
            if (previous1 == '\r'.code && previous2 == '\n'.code && previous3 == '\r'.code && value == '\n'.code) {
                return buffer.toString().removeSuffix("\r\n\r\n")
            }
            previous3 = previous2
            previous2 = previous1
            previous1 = value
        }
        return null
    }

    private fun readBody(input: BufferedInputStream, length: Int): String {
        val bytes = ByteArray(length.coerceAtMost(4 shl 20))
        var offset = 0
        while (offset < bytes.size) {
            val read = input.read(bytes, offset, bytes.size - offset)
            if (read < 0) break
            offset += read
        }
        return String(bytes, 0, offset, Charsets.UTF_8)
    }

    private fun respond(output: OutputStream, code: Int, body: String) {
        val bytes = body.toByteArray(Charsets.UTF_8)
        val header = "HTTP/1.1 $code ${if (code == 200) "OK" else "Error"}\r\n" +
            "content-type: application/json; charset=utf-8\r\n" +
            "content-length: ${bytes.size}\r\n" +
            "connection: close\r\n\r\n"
        output.write(header.toByteArray(Charsets.US_ASCII))
        output.write(bytes)
        output.flush()
    }

    companion object {
        private const val TAG = "OMB-WebBridge"
        private const val WEB_BRIDGE_FILE = "web-bridge.json"

        @Volatile private var instance: WebBridgeServer? = null

        fun start(context: android.content.Context) {
            instance?.let { return }
            synchronized(WebBridgeServer::class.java) {
                instance?.let { return }
                val bridge = WebBridgeServer(context.applicationContext)
                bridge.start()
                instance = bridge
            }
        }

        fun stop() {
            synchronized(WebBridgeServer::class.java) {
                instance?.stop()
                instance = null
            }
        }
    }
}
