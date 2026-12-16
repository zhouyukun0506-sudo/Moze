package com.openmausbot.android.feature.flutter

import android.content.Context
import com.openmausbot.android.BackendClient
import java.net.URI
import org.json.JSONArray
import org.json.JSONObject

internal object MozeConnectedApps {
    private val capabilities = JSONObject(mozeConnectedAppPolicy)
    private val id = Regex("[A-Za-z0-9][A-Za-z0-9_-]{0,127}")
    private val server = Regex("[a-z][a-z0-9_-]{0,31}")
    private val mail = Regex("[A-Za-z0-9_.+-]{1,180}@[A-Za-z0-9.-]{1,130}")
    data class Plan(val method: String, val path: String, val body: JSONObject?, val browser: String, val project: String)
    data class Answer(val raw: String, val external: String? = null)
    private fun text(v: Any?, max: Int = 4096) = v is String && v.length <= max && !v.contains('\u0000')
    private fun web(v: Any?) = text(v, 16000) && runCatching {
        val u = URI(v as String)
        u.scheme in setOf("https", "http") && !u.host.isNullOrEmpty() && u.rawUserInfo == null
    }.getOrDefault(false)
    private fun valid(t: String, v: Any?) = when (t) {
        "text" -> text(v, 512)
        "key" -> text(v)
        "bool" -> v is Boolean
        "transport" -> v in setOf("http","sse")
        "budget" -> v is Int && v in 0..2_000_000
        "secret" -> v == true || text(v)
        "headers","env" -> v is JSONObject && v.length() <= 48 && v.keys().asSequence().all { name ->
            val pattern = if(t=="headers") Regex("[A-Za-z0-9_-]{1,128}") else Regex("[A-Za-z_][A-Za-z0-9_]{0,127}")
            val value = v.opt(name)
            pattern.matches(name) && name !in setOf("__proto__","constructor","prototype") &&
                (value == true || text(value,16384) && (t!="headers" || !(value as String).any{it=='\r' || it=='\n'}))
        }
        "import" -> text(v,96000) && runCatching { JSONObject(v as String).length() > 0 }.getOrDefault(false)
        "port" -> v is Number && v.toInt() in 1..65535 && v.toDouble() == v.toInt().toDouble()
        "server" -> v is String && server.matches(v)
        "mail" -> v is String && mail.matches(v)
        "security" -> v in setOf("tls", "starttls")
        "url" -> web(v)
        "list" -> v is JSONArray && v.length() <= 128 && (0 until v.length()).all { text(v.opt(it), 512) }
        "mcpNames" -> v is JSONArray && v.length() <= 128 && (0 until v.length()).all { v.opt(it) is String && server.matches(v.optString(it)) }
        "accounts" -> v is JSONObject && v.length() <= 512 && v.keys().asSequence().all { n ->
            val ids = v.optJSONArray(n)
            id.matches(n) && ids != null && ids.length() <= 128 &&
                (0 until ids.length()).all { text(ids.opt(it),128) }
        }
        "scopes", "tools" -> v is JSONObject && v.length() <= 512 && v.keys().asSequence().all { n ->
            id.matches(n) && if (t == "scopes") v.opt(n) in setOf("read", "write") else {
                val row = v.optJSONObject(n)
                val list = row?.opt("tools")
                row?.length() == 1 && (list == "*" || (list is JSONArray && list.length() <= 1000 &&
                    (0 until list.length()).all { j -> text(list.opt(j), 180) }))
            }
        }
        else -> false
    }
    fun plan(op: String, args: JSONObject): Plan? {
        val p = capabilities.optJSONObject(op) ?: return null
        if (args.toString().length > 120_000) return null
        val parameters = p.getJSONObject("parameters")
        val keys = p.getJSONObject("input")
        if (args.keys().asSequence().any { !parameters.has(it) && !keys.has(it) }) return null
        var path = p.getString("path")
        for (name in parameters.keys()) {
            val value = args.opt(name)
            if (value !is String || !Regex(parameters.getString(name)).matches(value)) return null
            path = path.replace("{$name}", value) // validated ASCII; no URI delimiters besides email @/+ in a path segment
        }
        val body = JSONObject(p.getJSONObject("constants").toString())
        for (name in keys.keys()) {
            if (!args.has(name)) continue
            val value = args.opt(name)
            if (!valid(keys.getString(name), value)) return null
            val fields = name.split(".", limit = 2)
            if (fields.size == 1) body.put(name, value)
            else (body.optJSONObject(fields[0]) ?: JSONObject().also { body.put(fields[0], it) }).put(fields[1], value)
        }
        val method = p.getString("method")
        if (op == "mcpAdd" || op == "mcpEdit") {
            val http=body.has("url")
            val local=body.has("command")
            if (http==local || http && body.has("env") || local && (body.has("headers") || body.has("oauth"))) return null
            if (op=="mcpAdd") body.put("enabled",false)
        }
        return Plan(method, path, if (method == "GET" || method == "DELETE") null else body, p.optString("browser"), p.optString("project"))
    }
    private fun pick(value: JSONObject, keys: String) = JSONObject().also { out ->
        keys.split(" ").forEach { k -> if (value.has(k)) out.put(k, value.opt(k)) }
    }
    private fun bot(value: JSONObject) = pick(value, "id name title composio hidden connectorScopes connectorTools mcpServers modelSelection")
    private fun safeReply(value: Any?): Any? = when (value) {
        is JSONObject -> JSONObject().also { out ->
            for (key in value.keys()) {
                if (key.lowercase() !in setOf("token","apiKey".lowercase(),"key","password","smtpPassword".lowercase(),"headers","env","error","message","authorizationurl","verificationurl","url") || key == "url" && value.has("name") && value.optString("type") in setOf("http","sse","streamable-http") && web(value.opt(key)) && URI(value.optString(key)).rawQuery == null) {
                    out.put(key,safeReply(value.opt(key)))
                }
            }
        }
        is JSONArray -> JSONArray().also { out -> (0 until value.length()).forEach { out.put(safeReply(value.opt(it))) } }
        else -> value
    }
    internal fun external(raw: String, kind: String): String? {
        if (!web(raw)) return null
        val u=URI(raw)
        if (kind=="verificationUrl" && (u.scheme!="https" || u.host!="github.com")) return null
        return if (u.scheme=="https" || kind=="auth.authorizationUrl" && u.scheme=="http" &&
            u.host in setOf("localhost","127.0.0.1","[::1]","::1") && u.port in 1..65535 &&
            u.port!=BackendClient.PORT) raw else null
    }
    private fun keeping(body:JSONObject): Boolean =
        listOf("headers","env").any { field -> body.optJSONObject(field)?.let { values -> values.keys().asSequence().any { values.opt(it)==true } }==true }
            || body.optJSONObject("oauth")?.opt("clientSecret")==true
    private fun sameTarget(body:JSONObject, before:JSONObject):Boolean =
        if (body.has("url")) body.optString("url")==before.optString("url") && body.optString("type","http")==before.optString("type","http")
        else body.optString("command")==before.optString("command") && (body.optJSONArray("args")?.toString()?:"[]")==(before.optJSONArray("args")?.toString()?:"[]")
    fun execute(context: Context, operation: String, argsJson: String): Answer {
        val p = plan(operation, JSONObject(argsJson)) ?: return Answer("""{"ok":false,"code":"invalid"}""")
        val key = BackendClient.ensureToken(context)
        val session = BackendClient.request("GET", "/api/auth/session", bearer = key)
        val identity = JSONObject(session.body)
        val scopes = identity.optJSONArray("scopes") ?: JSONArray()
        if (session.code != 200 || identity.optString("kind") != "session" || identity.optString("via") != "bearer" ||
            (0 until scopes.length()).none { scopes.optString(it) == "admin" }) return Answer("""{"ok":false,"code":"denied"}""")
        if(operation=="mcpEdit" && p.body!=null && keeping(p.body)) {
            val check = BackendClient.request("GET","/api/mcp/servers",bearer=key)
            val servers = JSONObject(check.body).optJSONArray("servers") ?: JSONArray()
            if(check.code!=200 || (0 until servers.length()).none { i ->
                val one=servers.optJSONObject(i) ?: return@none false
                one.optString("name")==p.path.substringAfterLast('/') && sameTarget(p.body,one)
            }) return Answer("""{"ok":false,"code":"mcp_target_changed"}""")
        }
        val res = BackendClient.request(p.method, p.path, body=p.body?.toString(), bearer=key, timeoutMs=45_000)
        val decoded = runCatching { JSONObject(res.body) }.getOrDefault(JSONObject())
        if (res.code !in 200..299) return Answer(JSONObject().put("ok",false).put("status",res.code)
            .put("code", decoded.optString("code").takeIf { id.matches(it) } ?: when (res.code) {
                401,403 -> "denied"
                404 -> "not_found"
                409 -> "conflict"
                else -> "failed"
            }).toString())
        val link = when (p.browser) {
            "url" -> decoded.optString("url")
            "verificationUrl" -> decoded.optString("verificationUrl")
            "auth.authorizationUrl" -> decoded.optJSONObject("auth")?.optString("authorizationUrl") ?: ""
            else -> ""
        }
        val external = external(link,p.browser)
        if (external==null && (p.browser=="url" || p.browser=="verificationUrl" && decoded.optString("state")=="signing-in" ||
             p.browser=="auth.authorizationUrl" && decoded.optJSONObject("auth")?.optString("phase")=="waiting")) {
            return Answer("""{"ok":false,"code":"browser"}""")
        }
        val view = when (p.project) {
            "config" -> JSONObject().also { out -> listOf("composio","treg","postiz","features").forEach { k ->
                decoded.optJSONObject(k)?.let { out.put(k,pick(it,"configured mode included claudeUserMcp claudeUserSkills")) }
            } }
            "bots" -> JSONObject().put("bots",JSONArray().also { out ->
                val rows = decoded.optJSONArray("bots") ?: JSONArray()
                (0 until rows.length()).forEach { rows.optJSONObject(it)?.let { b -> out.put(bot(b)) } }
            })
            "bot" -> JSONObject().put("bot", bot(decoded.optJSONObject("bot") ?: JSONObject()))
            else -> decoded
        }
        return Answer(JSONObject().put("ok",true).put("data",safeReply(view)).toString(),external)
    }
}
