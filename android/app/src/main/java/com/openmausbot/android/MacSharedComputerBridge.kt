package com.openmausbot.android

import android.content.Context
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.SecureRandom
import kotlinx.coroutines.channels.Channel

/**
 * registers the paired Mac as a shared computer of this phone's own harness, so
 * the phone assistant's shared-computer tools can reach it. The phone session
 * owns the registration (not a side channel), and every job is executed on the
 * Mac through the paired Companion.
 *
 * This is deliberately the same session the chat uses: the harness only shows a
 * shared computer to turns started by the person who shared it.
 */
internal object MacSharedComputerBridge {
    private const val TAG = "MozeMacShared"
    private const val PREFS = "moze_mac_shared_computer"
    private const val SECRET_HEADER = "x-omb-computer-secret"
    private var started = false
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun start(context: Context) {
        synchronized(this) {
            if (started) return
            started = true
        }
        val app = context.applicationContext
        scope.launch { runLoop(app) }
    }

    private val changes = Channel<Unit>(Channel.CONFLATED)

    fun changed(context: Context, old: AssistantMacGrant?) {
        val app = context.applicationContext
        changes.trySend(Unit)
        if (old != null) scope.launch {
            val secret = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("secret", null) ?: return@launch
            runCatching {
                call(BackendClient.ensureToken(app), "POST", "/api/shared-computers/${old.registration}/disconnect",
                    "{}", secret, 5_000)
            }
        }
    }

    private suspend fun runLoop(context: Context) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val secret = prefs.getString("secret", null)
            ?: randomSecret().also { prefs.edit().putString("secret", it).apply() }
        var registered: AssistantMacGrant? = null
        while (currentCoroutineContext().isActive) {
            val grant = RemoteComputerLink.assistantGrant(context)
            val label = grant?.let { RemoteComputerLink.assistantLabel(context, it) }
            if (grant == null || label == null) {
                registered = null
                changes.receive()
                continue
            }
            try {
                val session = BackendClient.ensureToken(context)
                if (registered != grant) {
                    val body = JSONObject()
                        .put("id", grant.registration)
                        .put("name", "Mac · $label".take(120))
                        .put("environmentId", BackendClient.environmentId(context))
                        .put("folders", JSONArray())
                        .put("terminal", true)
                        .put("computer", true)
                        .put("platform", "darwin")
                    val reply = call(session, "POST", "/api/shared-computers/connect", body.toString(), secret, 12_000)
                    if (reply.code !in 200..299) {
                        delay(8_000)
                        continue
                    }
                    if (RemoteComputerLink.assistantGrant(context) != grant) {
                        changed(context, grant)
                        continue
                    }
                }
                registered = if (pollOnce(context, session, grant, secret)) grant else null
            } catch (t: Exception) {
                Log.w(TAG, "shared-computer loop: ${t.javaClass.simpleName}")
                registered = null
                delay(5_000)
            }
        }
    }

    /** Returns false when the harness no longer knows this registration, so the
     * loop registers again after a local-server restart or a data reset. */
    private suspend fun pollOnce(context: Context, session: String, grant: AssistantMacGrant, secret: String): Boolean {
        val computerId = grant.registration
        val poll = call(session, "POST", "/api/shared-computers/$computerId/poll", "{}", secret, 35_000)
        if (poll.code == 401 || poll.code == 403 || poll.code == 404) {
            delay(3_000)
            return false
        }
        if (poll.code !in 200..299) {
            delay(3_000)
            return true
        }
        val job = runCatching { JSONObject(poll.body).optJSONObject("job") }.getOrNull() ?: return true
        val jobId = job.optString("id")
        if (jobId.isBlank()) return true
        if (RemoteComputerLink.assistantLabel(context, grant) == null) {
            changed(context, grant)
            return false
        }
        val dispatch = AssistantMacDispatch(grant)
        fun renew(reply: BackendClient.Http): Boolean = dispatch.updateLease(
            reply.code,
            runCatching { JSONObject(reply.body).opt("active") == true }.getOrDefault(false),
        )
        val lease = call(session, "POST", "/api/shared-computers/$computerId/lease",
            JSONObject().put("jobId", jobId).toString(), secret, 8_000)
        if (!renew(lease)) return true
        val operation = job.optJSONObject("operation") ?: JSONObject()
        Log.i(TAG, "job ${operation.optString("action")} ${jobId.take(8)}")
        val result = coroutineScope {
            val heartbeat = launch {
                while (isActive) {
                    delay(1_000)
                    if (RemoteComputerLink.assistantGrant(context) != grant) {
                        dispatch.updateLease(0, false)
                        break
                    }
                    val renewed = runCatching {
                        renew(call(session, "POST", "/api/shared-computers/$computerId/lease",
                            JSONObject().put("jobId", jobId).toString(), secret, 6_000))
                    }.getOrElse { dispatch.updateLease(0, false) }
                    if (!renewed) break
                }
            }
            try {
                execute(context, dispatch, operation)
            } finally {
                heartbeat.cancel()
            }
        }
        // Do not publish screenshots or terminal output after withdrawal.
        if (RemoteComputerLink.assistantLabel(context, grant) == null) {
            changed(context, grant)
            return false
        }
        val report = if (dispatch.isActive) result
            else errorResult("任务授权已失效，请核实 Mac 上的执行结果。")
        val sent = call(session, "POST", "/api/shared-computers/$computerId/result",
            JSONObject().put("jobId", jobId).put("result", report).toString(), secret, 30_000)
        Log.i(TAG, "result ${report.optBoolean("isError", false)} HTTP ${sent.code}")
        return true
    }

    private suspend fun execute(context: Context, dispatch: AssistantMacDispatch, operation: JSONObject): JSONObject {
        if (RemoteComputerLink.assistantLabel(context, dispatch.grant) == null) {
            return errorResult("目标 Mac 已断开或授权已更改，任务已取消。")
        }
        val action = operation.optString("action")
        if (action == "computer_tools") {
            return JSONObject().put("content", JSONArray().put(JSONObject()
                .put("type", "text")
                .put("text", JSONObject().put("tools", COMPUTER_TOOLS).toString())))
        }
        if (action == "computer_call") {
            val name = operation.optString("tool_name")
            val args = operation.optJSONObject("arguments") ?: JSONObject()
            return try {
                RemoteComputerLink.desktopTool(context, dispatch, name, args)
            } catch (t: Throwable) {
                errorResult(t.message ?: "Mac 没有完成 $name。")
            }
        }
        if (action != "run_command") {
            return errorResult("Moze 还没有把 $action 转发到 Mac。")
        }
        val command = operation.optString("command")
        if (command.isBlank()) return errorResult("没有收到要运行的命令。")
        val seconds = operation.optInt("timeout_seconds", 120).coerceIn(1, 900)
        val receipt = try {
            RemoteComputerLink.runCommand(context, dispatch, command, seconds)
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Losing the reply never proves that replaying the request is safe.
            MacCommandReceipt.unknown()
        }
        val payload = JSONObject()
            .put("status", receipt.status)
            .put("exitCode", receipt.exitCode)
            .put("output", receipt.output)
            .put("stopped", receipt.stopped ?: JSONObject.NULL)
        return JSONObject().put("isError", receipt.isError)
            .put("content", JSONArray().put(JSONObject()
                .put("type", "text")
                .put("text", payload.toString())))
    }

    private fun errorResult(message: String): JSONObject = JSONObject()
        .put("content", JSONArray().put(JSONObject().put("type", "text").put("text", message)))
        .put("isError", true)

    private fun call(
        session: String,
        method: String,
        path: String,
        body: String?,
        secret: String?,
        timeoutMs: Int,
    ): BackendClient.Http {
        val connection = (URL(BackendClient.BASE + path).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 5_000
            readTimeout = timeoutMs
            instanceFollowRedirects = false
            useCaches = false
            setRequestProperty("accept", "application/json")
            setRequestProperty("authorization", "Bearer $session")
            if (secret != null) setRequestProperty(SECRET_HEADER, secret)
            if (body != null) {
                doOutput = true
                setRequestProperty("content-type", "application/json")
            }
        }
        return try {
            if (body != null) connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            BackendClient.Http(code, stream?.bufferedReader()?.use { it.readText() }.orEmpty())
        } finally {
            connection.disconnect()
        }
    }

    private val COMPUTER_TOOLS = JSONArray().apply {
        fun tool(name: String, description: String, properties: JSONObject) {
            put(JSONObject()
                .put("name", name)
                .put("description", description)
                .put("inputSchema", JSONObject()
                    .put("type", "object")
                    .put("properties", properties)
                    .put("additionalProperties", false)))
        }
        fun copyOf(source: JSONObject): JSONObject {
            val out = JSONObject()
            for (key in source.keys()) out.put(key, source.get(key))
            return out
        }
        val xy = JSONObject().put("x", JSONObject().put("type", "number")).put("y", JSONObject().put("type", "number"))
        tool("get_window_state", "截图查看 Mac 当前屏幕。", JSONObject().put("include_screenshot", JSONObject().put("type", "boolean")))
        tool("get_screen_size", "返回 Mac 屏幕的宽高（点）。", JSONObject())
        tool("click", "按屏幕像素坐标左键单击；可给 count。", copyOf(xy).put("count", JSONObject().put("type", "integer")))
        tool("double_click", "按像素坐标双击。", copyOf(xy))
        tool("right_click", "按像素坐标右键。", copyOf(xy))
        tool("move_cursor", "把鼠标移到像素坐标。", copyOf(xy))
        tool("type_text", "把一段文字粘贴到 Mac 当前焦点。", JSONObject().put("text", JSONObject().put("type", "string")))
        tool("press_key", "按一个键，可带 cmd/ctrl/alt/shift 修饰键。", JSONObject()
            .put("key", JSONObject().put("type", "string"))
            .put("modifiers", JSONObject().put("type", "array").put("items", JSONObject().put("type", "string"))))
        tool("hotkey", "组合键，例如 keys=[\"cmd\",\"c\"]。", JSONObject().put("keys", JSONObject().put("type", "array").put("items", JSONObject().put("type", "string"))))
        tool("scroll", "滚动；direction=up/down/left/right，amount 为行数。", JSONObject()
            .put("direction", JSONObject().put("type", "string"))
            .put("amount", JSONObject().put("type", "integer")))
        tool("list_apps", "列出 Mac 前台 App 名称。", JSONObject())
        tool("list_windows", "列出 Mac 窗口标题。", JSONObject())
    }

    private fun randomSecret(): String {
        val bytes = ByteArray(32)
        SecureRandom().nextBytes(bytes)
        return bytes.joinToString("") { "%02x".format(it) }
    }
}
