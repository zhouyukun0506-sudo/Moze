package com.openmausbot.android

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * The data layer the native Settings pages talk to.
 *
 * It deliberately uses exactly the interfaces the web app uses: the local
 * HTTP API the bundled Node server exposes (`/api/config`, `/api/instances`,
 * `/api/bots`, `/api/cloud/account/state`, `/api/window-prefs`) through
 * [BackendClient], and the same `PUT /api/config` patches the desktop's
 * credential handler and `ogb-shim.js` write.
 *
 * Requests are made as the phone's own local owner request (no browser
 * headers, `OMB_LOOPBACK_TRUST=service` + `x-openmausbot-host-owner`), which is the trust level the web page
 * gets from its paired session. When that is refused, the paired-session
 * fallback in [BackendClient.authorized] is used, so a stricter server build
 * still lets the native page read and write what the web page can.
 */
object SettingsApi {

    data class Result(val ok: Boolean, val code: Int, val body: String, val error: String? = null)

    private fun errorText(body: String): String = try {
        JSONObject(body).optString("error").ifBlank { body.take(240) }
    } catch (_: Throwable) {
        body.take(240)
    }

    /** Owner-trust call routed to Active Mac Brain when connected, otherwise loopback. */
    fun call(context: Context, method: String, path: String, body: String? = null, timeoutMs: Int = 10_000): Result = try {
        val activeId = RemoteComputerLink.shouldRouteToActiveBrain(context, method, path)
        if (activeId != null) {
            val proxied = RemoteComputerLink.proxyHttp(context, activeId, method, path, body, timeoutMs)
            Result(proxied.code in 200..299, proxied.code, proxied.body, if (proxied.code in 200..299) null else errorText(proxied.body))
        } else {
            val owner = BackendClient.request(
                method,
                path,
                body,
                bearer = null,
                hostOwner = BackendClient.hostOwnerToken(context),
                timeoutMs = timeoutMs,
            )
            if (owner.code == 401 || owner.code == 403) {
                val paired = BackendClient.authorized(context, method, path, body, timeoutMs)
                Result(paired.code in 200..299, paired.code, paired.body, if (paired.code in 200..299) null else errorText(paired.body))
            } else {
                Result(owner.code in 200..299, owner.code, owner.body, if (owner.code in 200..299) null else errorText(owner.body))
            }
        }
    } catch (t: Throwable) {
        Result(false, -1, "", t.message ?: t.javaClass.simpleName)
    }

    private fun json(context: Context, path: String): JSONObject? {
        val result = call(context, "GET", path)
        if (!result.ok) return null
        return try {
            JSONObject(result.body)
        } catch (_: Throwable) {
            null
        }
    }

    // ------------------------------------------------------------------ config

    /** `GET /api/config` — the same status object the web settings page reads. */
    fun config(context: Context): JSONObject? = json(context, "/api/config")

    /** `PUT /api/config` with the same partial patch shape the web uses. */
    fun patchConfig(context: Context, patch: JSONObject): Result {
        if (patch.length() == 0) return Result(false, 400, "", "nothing to save")
        return call(context, "PUT", "/api/config", patch.toString(), timeoutMs = 20_000)
    }

    /**
     * The server persists some settings in `config.json` without echoing them
     * back in `GET /api/config` (`ui.iuiFrequency`, `defaultModelSelection`).
     * The file is the canonical store the server itself reads for those, so the
     * native page reads it the same way the harness prompt builder does.
     */
    fun storedConfig(context: Context): JSONObject? = try {
        val file = File(AppEnv(context).dataDir, "config.json")
        if (!file.isFile) null else JSONObject(file.readText())
    } catch (_: Throwable) {
        null
    }

    fun iuiFrequency(context: Context): String {
        val value = storedFrequency(context).orEmpty()
        return if (value in setOf("always", "often", "auto", "off")) value else "always"
    }

    private fun storedFrequency(context: Context): String? =
        storedConfig(context)?.optJSONObject("ui")?.optString("iuiFrequency")

    fun saveIuiFrequency(context: Context, value: String): Result =
        patchConfig(context, JSONObject().put("ui", JSONObject().put("iuiFrequency", value)))

    /**
     * Persists `ui.iuiFrequency` and reports whether the stored value really
     * changed.
     *
     * Preferred path: the same `PUT /api/config {ui:{iuiFrequency}}` the web
     * settings card sends. Builds whose `appConfigPatchSchema` carries the `ui`
     * section persist it there; `GET /api/config` does not echo every stored
     * key, so the result is verified against the stored config rather than the
     * response body.
     *
     * Fallback for this server build: its patch schema strips `ui`, so that
     * PUT answers "nothing to save" (verified on 0.1.193+android.1). The stored
     * config schema does carry `ui.iuiFrequency`, and the harness prompt builder
     * reads it from `config.json` on every turn, so the one key is merged into
     * that same file. A server patch that lets the PUT through is picked up
     * automatically; this fallback is then only a verification read.
     */
    fun saveIuiFrequencyDurable(context: Context, value: String): Boolean {
        if (patchConfig(context, JSONObject().put("ui", JSONObject().put("iuiFrequency", value))).ok &&
            storedFrequency(context) == value
        ) {
            return true
        }
        val merged = mergeStoredConfig(context) { root ->
            val ui = root.optJSONObject("ui") ?: JSONObject()
            ui.put("iuiFrequency", value)
            root.put("ui", ui)
        }
        return merged && storedFrequency(context) == value
    }

    /** Merge one key into `config.json` without touching anything the server owns. */
    private fun mergeStoredConfig(context: Context, mutate: (JSONObject) -> Unit): Boolean = try {
        val dir = AppEnv(context).dataDir
        val file = File(dir, "config.json")
        val root = if (file.isFile) JSONObject(file.readText()) else JSONObject()
        mutate(root)
        val text = root.toString(2)
        val temp = File(dir, "config.json.native-tmp")
        temp.writeText(text)
        if (!temp.renameTo(file)) {
            file.writeText(text)
            temp.delete()
        }
        true
    } catch (_: Throwable) {
        false
    }

    /** The authenticated `/api/health` answer (server version, pid, uptime). */
    fun health(context: Context): JSONObject? = try {
        BackendClient.health(BackendClient.storedToken(context))
    } catch (_: Throwable) {
        null
    }

    fun defaultModelSelection(context: Context): JSONObject? =
        storedConfig(context)?.optJSONObject("defaultModelSelection")

    fun saveDefaultModel(
        context: Context,
        instanceId: String,
        model: String,
        effort: String? = null,
        variant: String? = null,
    ): Result {
        val selection = JSONObject()
            .put("instanceId", instanceId)
            .put("model", model)
        if (!variant.isNullOrBlank()) selection.put("variant", variant)
        else if (!effort.isNullOrBlank()) selection.put("effort", effort)
        return patchConfig(
            context,
            JSONObject().put("defaultModelSelection", selection),
        )
    }

    // ---------------------------------------------------------------- engines

    data class VariantOption(val id: String, val label: String)

    data class ModelOption(
        val id: String,
        val label: String,
        val variants: List<VariantOption> = emptyList(),
        val contextWindow: Long? = null,
        // null: inherit the driver catalog. An explicitly empty list opts out.
        val effortLevels: List<String>? = null,
    )

    data class Engine(
        val instanceId: String,
        val displayName: String,
        val state: String,
        val reason: String,
        val defaultModel: String?,
        val options: List<ModelOption>,
        val effortLevels: List<String> = emptyList(),
        val driverKind: String = "",
        val authenticated: Boolean? = null,
        val accountEmail: String? = null,
        val authMethod: String? = null,
        val signOut: Boolean = false,
        val cli: String? = null,
        val cliDefault: String? = null,
        val cliCandidates: List<String> = emptyList(),
        val installCommands: Map<String, String> = emptyMap(),
        val installServerAvailable: Boolean = false,
        val npmPackage: String? = null,
        val docsUrl: String? = null,
        val signInCommand: String? = null,
    ) {
        val ready: Boolean get() = state == "available"
        val needsSignIn: Boolean get() = ready && authenticated == false && authMethod != null
        val hasAuth: Boolean get() = authMethod != null
        val needsCli: Boolean get() = !ready
    }

    /** `GET /api/instances` — provider instances and their model catalogs. */
    fun engines(context: Context, fresh: Boolean = false): List<Engine>? {
        val payload = json(context, if (fresh) "/api/instances?fresh=1" else "/api/instances") ?: return null
        val array = payload.optJSONArray("instances") ?: return emptyList()
        val out = ArrayList<Engine>(array.length())
        for (i in 0 until array.length()) {
            val entry = array.optJSONObject(i) ?: continue
            val snapshot = entry.optJSONObject("snapshot") ?: JSONObject()
            val models = entry.optJSONObject("models") ?: JSONObject()
            val options = ArrayList<ModelOption>()
            models.optJSONArray("options")?.let { list ->
                for (index in 0 until list.length()) {
                    val option = list.optJSONObject(index) ?: continue
                    val id = option.optString("id").ifBlank { continue }
                    val variants = ArrayList<VariantOption>()
                    option.optJSONArray("variants")?.let { varArray ->
                        for (vIndex in 0 until varArray.length()) {
                            val vObj = varArray.optJSONObject(vIndex) ?: continue
                            val vId = vObj.optString("id").ifBlank { continue }
                            val vLabel = vObj.optString("label").ifBlank { vId }
                            variants.add(VariantOption(vId, vLabel))
                        }
                    }
                    val contextWindow = (option.opt("contextWindow") as? Number)
                        ?.toLong()?.takeIf { it > 0L }
                    val modelEfforts = if (!option.has("effortLevels")) null else {
                        val levels = option.optJSONArray("effortLevels")
                        (0 until (levels?.length() ?: 0)).mapNotNull { index ->
                            (levels?.opt(index) as? String)?.takeIf { it.isNotBlank() }
                        }.distinct()
                    }
                    options.add(ModelOption(
                        id, option.optString("label").ifBlank { id }, variants,
                        contextWindow, modelEfforts,
                    ))
                }
            }
            val effortLevels = ArrayList<String>()
            entry.optJSONObject("capabilities")?.optJSONArray("effortLevels")?.let { arr ->
                for (index in 0 until arr.length()) {
                    arr.optString(index).takeIf { it.isNotBlank() }?.let(effortLevels::add)
                }
            }
            val install = entry.optJSONObject("install")
            val commands = LinkedHashMap<String, String>()
            install?.optJSONObject("command")?.let { command ->
                val keys = command.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    val value = command.optString(key)
                    if (value.isNotBlank()) commands[key] = value
                }
            }
            val authentication = entry.optJSONObject("authentication")
            val candidates = ArrayList<String>()
            entry.optJSONArray("cliCandidates")?.let { list ->
                for (index in 0 until list.length()) {
                    val value = list.optString(index)
                    if (value.isNotBlank()) candidates.add(value)
                }
            }
            out.add(
                Engine(
                    instanceId = entry.optString("instanceId"),
                    displayName = entry.optString("displayName").ifBlank { entry.optString("driverKind") },
                    state = snapshot.optString("state").ifBlank { "unknown" },
                    reason = snapshot.optString("reason"),
                    defaultModel = models.optString("default").ifBlank { null },
                    options = options,
                    effortLevels = effortLevels,
                    driverKind = entry.optString("driverKind"),
                    authenticated = if (snapshot.has("authenticated") && !snapshot.isNull("authenticated")) {
                        snapshot.optBoolean("authenticated")
                    } else {
                        null
                    },
                    accountEmail = snapshot.optJSONObject("account")?.optString("email")?.ifBlank { null },
                    authMethod = authentication?.optString("method")?.ifBlank { null },
                    signOut = authentication?.optBoolean("signOut", false) == true,
                    cli = entry.optString("cli").ifBlank { null },
                    cliDefault = entry.optString("cliDefault").ifBlank { null },
                    cliCandidates = candidates,
                    installCommands = commands,
                    installServerAvailable = install?.optJSONObject("server") != null,
                    npmPackage = install?.optString("npmPackage")?.ifBlank { null },
                    docsUrl = install?.optString("docsUrl")?.ifBlank { null },
                    signInCommand = install?.optString("signInCommand")?.ifBlank { null },
                ),
            )
        }
        return out
    }

    // ------------------------------------------------------------------- bots

    data class BotSelection(val botId: String, val name: String, val instanceId: String?, val model: String?)

    /** `GET /api/bots` — each bot's selected model, exactly the field the web model menu edits. */
    fun bots(context: Context): List<BotSelection>? {
        val payload = json(context, "/api/bots") ?: return null
        val array = payload.optJSONArray("bots") ?: return emptyList()
        val out = ArrayList<BotSelection>(array.length())
        for (i in 0 until array.length()) {
            val bot = array.optJSONObject(i) ?: continue
            val id = bot.optString("id").ifBlank { continue }
            val selection = bot.optJSONObject("modelSelection")
            out.add(
                BotSelection(
                    botId = id,
                    name = bot.optString("name").ifBlank { id },
                    instanceId = selection?.optString("instanceId")?.ifBlank { null },
                    model = selection?.optString("model")?.ifBlank { null },
                ),
            )
        }
        return out
    }

    /** `PATCH /api/bots/{id}` with a model selection, the web model menu's own call. */
    fun saveBotModel(context: Context, botId: String, instanceId: String, model: String): Result =
        call(
            context,
            "PATCH",
            "/api/bots/$botId",
            JSONObject().put(
                "modelSelection",
                JSONObject().put("instanceId", instanceId).put("model", model),
            ).toString(),
        )

    // --------------------------------------------------------------- accounts

    fun cloudState(context: Context): JSONObject? = json(context, "/api/cloud/account/state")

    // ---------------------------------------------------------- provider keys

    /**
     * One API-key entry in Settings -> AI. [credentialName] and [section] match
     * exactly what [CredentialPatch] / `ogb-shim.js` write today, so a key saved
     * here is the same key the web page and the harnesses read.
     */
    data class KeyEntry(
        val instanceId: String,
        val credentialName: String,
        val section: String,
        val label: String,
    )

    val keyEntries: List<KeyEntry> = listOf(
        KeyEntry("opencodeGo", "opencodeGoApiKey", "opencodeGo", "OpenCode"),
        KeyEntry("deepseek", "deepseekApiKey", "deepseek", "DeepSeek"),
        KeyEntry("openai", "openaiApiKey", "openai", "OpenAI"),
        KeyEntry("anthropic", "anthropicApiKey", "anthropic", "Claude (Anthropic)"),
        KeyEntry("openrouter", "openrouterApiKey", "openrouter", "OpenRouter"),
        KeyEntry("xaiApi", "xaiApiKey", "xai", "xAI (Grok)"),
        KeyEntry("mistral", "mistralApiKey", "mistral", "Mistral"),
        KeyEntry("cerebras", "cerebrasApiKey", "cerebras", "Cerebras"),
        KeyEntry("groq", "groqApiKey", "groq", "Groq"),
        KeyEntry("greenference", "greenferenceApiKey", "greenference", "Greenference"),
        KeyEntry("modelgo", "modelgoApiKey", "modelgo", "ModelGo"),
        KeyEntry("meta", "metaApiKey", "meta", "Meta"),
        KeyEntry("openaiCompat", "openaiCompatApiKey", "openaiCompat", "OpenAI-compatible"),
    )

    private val engineKeyAliases = mapOf(
        "claude" to "anthropic",
        "codex" to "openai",
        "chatgpt" to "openai",
        "droid" to "openai",
        "commandCode" to "openai",
        "grok" to "xaiApi",
    )

    fun keyEntryFor(instanceId: String): KeyEntry? {
        val id = engineKeyAliases[instanceId] ?: instanceId
        return keyEntries.firstOrNull { it.instanceId == id || it.section == id }
    }

    /** True when `GET /api/config` reports a key for that section (`{configured:true}`). */
    fun configured(config: JSONObject?, section: String): Boolean =
        config?.optJSONObject(section)?.optBoolean("configured", false) == true

    /**
     * Save one provider key: mirror it into the device keystore (as the bridge's
     * `credential.set` does) and PUT the same `{section:{key}}` patch the web
     * uses. Returns the PUT result.
     */
    fun saveKey(context: Context, entry: KeyEntry, value: String): Result {
        val patch = CredentialPatch.patch(entry.credentialName, value, null)
            ?: return Result(false, -1, "", "This key cannot be saved from this app.")
        if (value.isNotBlank()) {
            try {
                SecureCredentialStore(context).put("credential:${entry.credentialName}", value)
            } catch (_: Throwable) {
            }
        }
        return patchConfig(context, patch)
    }

    fun clearKey(context: Context, entry: KeyEntry): Result {
        try {
            SecureCredentialStore(context).remove("credential:${entry.credentialName}")
        } catch (_: Throwable) {
        }
        val patch = CredentialPatch.patch(entry.credentialName, "", null)
            ?: return Result(false, -1, "", "This key cannot be changed from this app.")
        return patchConfig(context, patch)
    }

    // --------------------------------------------------------- multi-key vault

    fun multiKeyVault(context: Context): JSONObject? = json(context, "/api/keys")

    fun addMultiKey(
        context: Context,
        section: String,
        label: String,
        key: String,
        baseUrl: String? = null,
        activate: Boolean = true,
    ): Result = call(
        context,
        "POST",
        "/api/keys/$section",
        JSONObject().apply {
            put("label", label)
            put("key", key)
            if (!baseUrl.isNullOrBlank()) put("baseUrl", baseUrl)
            put("activate", activate)
        }.toString(),
    )

    fun patchMultiKey(context: Context, section: String, id: String, patch: JSONObject): Result =
        call(context, "PATCH", "/api/keys/$section/$id", patch.toString())

    fun deleteMultiKey(context: Context, section: String, id: String): Result =
        call(context, "DELETE", "/api/keys/$section/$id")

    fun testMultiKey(context: Context, section: String, id: String): Result =
        call(context, "POST", "/api/keys/$section/$id/test", "{}", timeoutMs = 20_000)

    fun setMultiKeyStrategy(context: Context, section: String, strategy: String): Result =
        call(
            context,
            "PATCH",
            "/api/keys/$section/strategy",
            JSONObject().put("strategy", strategy).toString(),
        )

    // ----------------------------------------------------------- window prefs

    /**
     * `PUT /api/window-prefs` — the same report the web app sends whenever an
     * appearance preference changes. The server keeps it for bots and open
     * windows to read; the value's own persistence is localStorage, which the
     * native appearance page writes through [SettingsWebPrefs].
     */
    fun reportWindowPrefs(context: Context, id: String, value: Any): Result {
        val payload = JSONObject().put("values", JSONObject().put(id, value))
        return call(context, "PUT", "/api/window-prefs", payload.toString())
    }

    // ---------------------------------------------------------------- helpers

    fun arrayLength(array: JSONArray?): Int = array?.length() ?: 0

    /** The workspace display name the root row uses (web shows the place name here). */
    fun placeName(context: Context): String = try {
        WorkspaceStore(context).active().name
    } catch (_: Throwable) {
        ""
    }
}
