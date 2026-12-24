package com.openmausbot.android

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import com.openmausbot.android.core.state.StateStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant
import java.time.LocalDate

/**
 * The Settings data layer (wave 3).
 *
 * Settings has two kinds of data:
 *
 *  1. **Shared app domains** — config/bots/usage/harness. These are owned by
 *     [com.openmausbot.android.core.state.AppState] and the pages collect them;
 *     no settings page ever loads its own copy of them.
 *  2. **Settings-only domains** — provider instances, the Vault, the usage
 *     ledger breakdown, usage caps, paired sessions, the cloud account, server
 *     health, update checks and workspace backups. One [StateStore] per domain
 *     lives here (the same store primitive AppState uses), so a page observes
 *     the single cached snapshot and asks it to refresh only on open, retry or
 *     after a mutation. There is no per-page polling loop.
 *
 * Every request uses [SettingsApi.call] — the same owner-trust loopback client
 * the existing native Settings pages use — so the native page reads and writes
 * exactly what the web settings page does, and nothing new is invented locally.
 * The backup transfer needs streaming, so it uses [BackendClient]'s address and
 * token policy directly.
 *
 * Mutations invalidate [com.openmausbot.android.core.state.AppState] where the
 * data is shared (config/bots/usage) so the Home hero and the next page open
 * agree with the change.
 */
object SettingsData {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var appContext: Context? = null

    fun init(context: Context) {
        appContext = context.applicationContext ?: context
    }

    private fun context(): Context = appContext
        ?: throw IllegalStateException("SettingsData.init(context) was not called")

    private fun requireJson(path: String, timeoutMs: Int = 10_000): JSONObject {
        val result = SettingsApi.call(context(), "GET", path, timeoutMs = timeoutMs)
        if (!result.ok) throw IOException(result.error?.takeIf { it.isNotBlank() } ?: "HTTP ${result.code}")
        return try {
            JSONObject(result.body)
        } catch (_: Throwable) {
            throw IOException("Invalid JSON from $path")
        }
    }

    // ---------------------------------------------------------------- stores

    /** `/api/config` as raw JSON: the provider `configured` flags and the feature switches. */
    val configRaw = StateStore("settings-config", scope) {
        SettingsApi.config(context()) ?: throw IOException("The server did not answer /api/config")
    }

    /** `/api/instances` — every provider instance with its models and state. */
    val engines = StateStore("settings-engines", scope) {
        SettingsApi.engines(context()) ?: throw IOException("The server did not answer /api/instances")
    }

    /** `GET /api/vault` — saved secrets (never their values) and linked password managers. */
    val vault = StateStore("settings-vault", scope) { loadVault(context()) }

    /** `GET /api/usage` — the token/cost ledger for the selected window, grouped by bot. */
    val usage = StateStore("settings-usage", scope) { loadUsage(context()) }

    /** `GET /api/usage/caps` — the usage caps in force, what the environment sets and their use now. */
    val usageCaps = StateStore("settings-caps", scope) { loadUsageCaps(context()) }

    /** `GET /api/auth/sessions` — the browsers/phones paired to this server. */
    val sessions = StateStore("settings-sessions", scope) { loadSessions(context()) }

    /** The MausBot Cloud account state (device-code sign-in). */
    val cloud = StateStore("settings-cloud", scope) { loadCloudState(context()) }

    /** Authenticated `/api/health` — server version, pid, uptime. */
    val health = StateStore("settings-health", scope) { loadHealth(context()) }

    /** `GET /api/updates/check` — whether a newer build exists. */
    val updates = StateStore("settings-updates", scope) { loadUpdates(context()) }

    /** The persisted IUI frequency (`config.json` `ui.iuiFrequency`, the file the harness reads). */
    val iuiFrequency = StateStore("settings-iui", scope) { SettingsApi.iuiFrequency(context()) }

    /** `GET /api/workspace-backup/status` — busy/pending-restore and the last safety copy. */
    val backup = StateStore("settings-backup", scope) { loadBackupStatus(context()) }

    // --------------------------------------------------------------- usage

    /** The window the Spending page shows: 7 or 30 days (the web page's default is 30). */
    @Volatile
    var usageWindowDays: Int = 30
        private set

    fun setUsageWindow(days: Int) {
        val next = if (days <= 7) 7 else 30
        if (next == usageWindowDays) return
        usageWindowDays = next
        usage.refresh(force = true)
    }

    private fun loadUsage(context: Context): UsageData {
        val to = LocalDate.now()
        val from = to.minusDays((usageWindowDays - 1).toLong())
        val root = requireJson("/api/usage?from=$from&to=$to&groupBy=bot", timeoutMs = 25_000)
        val groups = ArrayList<UsageGroupRow>()
        root.optJSONArray("groups")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                groups.add(
                    UsageGroupRow(
                        key = row.optString("key"),
                        label = row.optString("label").ifBlank { row.optString("key") },
                        turns = row.optInt("turns", 0),
                        input = row.optLong("input", 0L),
                        output = row.optLong("output", 0L),
                        cachedInput = row.optLong("cachedInput", 0L),
                        costUsd = nullableDouble(row, "costUsd"),
                        estimatedUsd = nullableDouble(row, "estimatedUsd"),
                        unpriced = row.optInt("unpriced", 0),
                        barTokens = if (row.has("barTokens")) row.optLong("barTokens", 0L) else null,
                    ),
                )
            }
        }
        val total = root.optJSONObject("total")
        val budget = root.optJSONObject("budget")?.let(::parseBudget)
        val caps = root.optJSONObject("caps")?.let(::parseCaps)
        val notBilled = root.optJSONObject("notBilled")
        return UsageData(
            fromDay = root.optString("from", from.toString()).take(10),
            toDay = root.optString("to", to.toString()).take(10),
            groupBy = root.optString("groupBy", "bot"),
            groups = groups,
            totalTurns = total?.optInt("turns", 0) ?: groups.sumOf { it.turns },
            totalUnpriced = total?.optInt("unpriced", 0) ?: groups.sumOf { it.unpriced },
            totalCostUsd = total?.let { nullableDouble(it, "costUsd") } ?: groups.sumOf { it.costUsd ?: 0.0 },
            totalTokens = groups.sumOf { it.input + it.output },
            budget = budget,
            caps = caps,
            notBilledUsd = notBilled?.optDouble("usd", 0.0) ?: 0.0,
            notBilledTurns = notBilled?.optInt("turns", 0) ?: 0,
            currency = root.optJSONObject("billing")?.let { nullableString(it, "currency") }.orEmpty(),
        )
    }

    private fun parseBudget(row: JSONObject): SpendBudget = SpendBudget(
        month = nullableString(row, "month").orEmpty(),
        monthlyUsd = row.optDouble("monthlyUsd", 0.0),
        spentUsd = row.optDouble("spentUsd", 0.0),
        percent = row.optDouble("percent", 0.0),
        warnAtPercent = row.optInt("warnAtPercent", 80),
        warn = row.optBoolean("warn", false),
        exceeded = row.optBoolean("exceeded", false),
    )

    private fun parseCaps(root: JSONObject): UsageCapsData {
        val caps = ArrayList<UsageCapState>()
        root.optJSONArray("caps")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                caps.add(
                    UsageCapState(
                        id = row.optString("id"),
                        scope = row.optString("scope", "server"),
                        botId = nullableString(row, "botId"),
                        period = row.optString("period", "day"),
                        unit = row.optString("unit", "usd"),
                        limit = row.optDouble("limit", 0.0),
                        used = row.optDouble("used", 0.0),
                        percent = row.optDouble("percent", 0.0),
                        warn = row.optBoolean("warn", false),
                        reached = row.optBoolean("reached", false),
                        periodKey = row.optString("periodKey"),
                        resetsAt = row.optLong("resetsAt", 0L),
                    ),
                )
            }
        }
        val server = parseLimits(root.optJSONObject("server"))
        val bots = LinkedHashMap<String, CapsLimits>()
        root.optJSONObject("bots")?.let { object_ ->
            val keys = object_.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                object_.optJSONObject(key)?.let { bots[key] = parseLimits(it) }
            }
        }
        val env = root.optJSONObject("env")
        val envServer = LinkedHashSet<String>()
        env?.optJSONArray("server")?.let { array ->
            for (index in 0 until array.length()) envServer.add(array.optString(index))
        }
        return UsageCapsData(
            stops = root.optString("stops", "unattended"),
            savedStops = root.optString("savedStops", "unattended"),
            server = server,
            bots = bots,
            caps = caps,
            envStopsLocked = env?.optBoolean("stops", false) == true,
            envServerLocked = envServer,
        )
    }

    private fun parseLimits(row: JSONObject?): CapsLimits = CapsLimits(
        dailyUsd = row?.let { nullableDouble(it, "dailyUsd") },
        monthlyUsd = row?.let { nullableDouble(it, "monthlyUsd") },
        dailyTokens = row?.let { nullableLong(it, "dailyTokens") },
        monthlyTokens = row?.let { nullableLong(it, "monthlyTokens") },
    )

    private fun loadUsageCaps(context: Context): UsageCapsData = parseCaps(requireJson("/api/usage/caps"))

    /** The caps as the PUT body wants them: only the limits that are set, zero/absent meaning no cap. */
    fun capsPatch(stops: String, server: CapsLimits, bots: Map<String, CapsLimits>): JSONObject = JSONObject().apply {
        put("stops", stops)
        put("server", limitsJson(server))
        val botJson = JSONObject()
        for ((botId, limits) in bots) {
            val encoded = limitsJson(limits)
            if (encoded.length() > 0) botJson.put(botId, encoded)
        }
        put("bots", botJson)
    }

    private fun limitsJson(limits: CapsLimits): JSONObject = JSONObject().apply {
        limits.dailyUsd?.takeIf { it > 0 }?.let { put("dailyUsd", it) }
        limits.monthlyUsd?.takeIf { it > 0 }?.let { put("monthlyUsd", it) }
        limits.dailyTokens?.takeIf { it > 0 }?.let { put("dailyTokens", it) }
        limits.monthlyTokens?.takeIf { it > 0 }?.let { put("monthlyTokens", it) }
    }

    fun saveCaps(context: Context, patch: JSONObject): SettingsApi.Result =
        SettingsApi.call(context, "PUT", "/api/usage/caps", patch.toString())

    /** The monthly budget lives in `PUT /api/config {budgets:{…}}`. */
    fun saveBudget(context: Context, monthlyUsd: Double, warnAtPercent: Int): SettingsApi.Result =
        SettingsApi.patchConfig(
            context,
            JSONObject().put(
                "budgets",
                JSONObject().put("monthlyUsd", monthlyUsd).put("warnAtPercent", warnAtPercent.coerceIn(1, 100)),
            ),
        )

    // --------------------------------------------------------------- vault

    private fun loadVault(context: Context): VaultData {
        val root = requireJson("/api/vault")
        val secrets = ArrayList<VaultSecretRow>()
        var linked = 0
        root.optJSONArray("secrets")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                if (row.optString("source") == "linked") {
                    linked += 1
                    continue
                }
                secrets.add(
                    VaultSecretRow(
                        id = row.optString("id"),
                        name = row.optString("name").ifBlank { row.optString("id") },
                        bots = botsLabel(row.opt("bots")),
                        source = row.optString("source", "settings"),
                        createdAt = row.optLong("createdAt", 0L),
                        updatedAt = row.optLong("updatedAt", 0L),
                        lastUsedAt = nullableLong(row, "lastUsedAt"),
                        refOnly = row.optBoolean("refOnly", false),
                    ),
                )
            }
        }
        return VaultData(
            secrets = secrets,
            linkedCount = linked,
            loginsCount = root.optJSONArray("logins")?.length() ?: 0,
            onePasswordConnected = root.optJSONObject("onePassword")?.optBoolean("connected") == true,
            bitwardenConnected = root.optJSONObject("bitwarden")?.optBoolean("connected") == true,
        )
    }

    private fun botsLabel(value: Any?): String = when (value) {
        null -> "all"
        is String -> value
        is JSONArray -> buildList {
            for (index in 0 until value.length()) {
                val id = value.optString(index)
                if (id.isNotBlank()) add(id)
            }
        }.joinToString(", ")
        else -> value.toString()
    }

    fun saveVaultSecret(context: Context, name: String, value: String, bots: String = "all"): SettingsApi.Result =
        SettingsApi.call(
            context,
            "POST",
            "/api/vault/secrets",
            JSONObject().put("name", name).put("value", value).put("bots", bots).toString(),
        )

    fun removeVaultSecret(context: Context, id: String): SettingsApi.Result =
        SettingsApi.call(context, "DELETE", "/api/vault/secrets/${Uri.encode(id)}")

    // ------------------------------------------------------------ sessions

    private fun loadSessions(context: Context): SessionsData {
        val root = requireJson("/api/auth/sessions")
        val rows = ArrayList<PairedSessionRow>()
        root.optJSONArray("sessions")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                rows.add(
                    PairedSessionRow(
                        id = row.optString("id"),
                        label = nullableString(row, "label") ?: row.optString("source", "Paired browser"),
                        createdAt = row.optLong("createdAt", 0L),
                        lastSeenAt = nullableLong(row, "lastSeenAt") ?: nullableLong(row, "lastUsedAt"),
                        source = row.optString("source"),
                        scopes = row.optJSONArray("scopes")?.let { scopeArray ->
                            buildList { for (i in 0 until scopeArray.length()) add(scopeArray.optString(i)) }
                        } ?: emptyList(),
                        current = row.optBoolean("current", false),
                    ),
                )
            }
        }
        return SessionsData(rows)
    }

    fun revokeSession(context: Context, id: String): SettingsApi.Result =
        SettingsApi.call(context, "DELETE", "/api/auth/sessions/${Uri.encode(id)}")

    // --------------------------------------------------------------- cloud

    internal fun loadCloudState(context: Context): CloudAccountState = parseCloud(requireJson("/api/cloud/account/state"))

    /** Starts the device-code sign-in; the answer carries the code and (when the server can) the verification URL. */
    fun startCloudSignIn(context: Context): CloudAccountState {
        val result = SettingsApi.call(context, "POST", "/api/cloud/account/signin", "{}", timeoutMs = 25_000)
        if (!result.ok) throw IOException(result.error?.takeIf { it.isNotBlank() } ?: "HTTP ${result.code}")
        val state = parseCloud(JSONObject(result.body))
        lastVerificationUri = state.verificationUri
        return state
    }

    /** Continues the poll the account client runs on its own timer; returns the latest state. */
    fun pollCloudSignIn(context: Context): CloudAccountState {
        val result = SettingsApi.call(context, "POST", "/api/cloud/account/signin/verify", "{}", timeoutMs = 20_000)
        if (!result.ok) throw IOException(result.error?.takeIf { it.isNotBlank() } ?: "HTTP ${result.code}")
        return parseCloud(JSONObject(result.body))
    }

    fun signOutCloud(context: Context): CloudAccountState {
        val result = SettingsApi.call(context, "POST", "/api/cloud/account/signout", "{}", timeoutMs = 20_000)
        if (!result.ok) throw IOException(result.error?.takeIf { it.isNotBlank() } ?: "HTTP ${result.code}")
        return parseCloud(JSONObject(result.body))
    }

    /** The verification URL from the latest `signin` start (the GET state does not carry it). */
    @Volatile
    var lastVerificationUri: String? = null
        private set

    private fun parseCloud(root: JSONObject): CloudAccountState {
        val enrollment = root.optJSONObject("enrollment")
        val account = root.optJSONObject("account")
        val lastPlan = root.optJSONObject("lastPlan")
        val entitlement = root.optJSONObject("entitlement")
        val linkedPlan = lastPlan ?: entitlement
        return CloudAccountState(
            status = root.optString("status", "signed-out"),
            message = nullableString(root, "message"),
            email = account?.let { nullableString(it, "email") },
            accountId = account?.let { nullableString(it, "id") },
            plan = nullableString(root, "plan"),
            tier = nullableString(root, "tier") ?: lastPlan?.let { nullableString(it, "tier") },
            lastPlanTier = linkedPlan?.let { nullableString(it, "tier") },
            deviceId = nullableString(root, "deviceId"),
            enrollmentCode = enrollment?.let { nullableString(it, "userCode") },
            enrollmentExpiresAt = enrollment?.optLong("expiresAt", 0L) ?: 0L,
            verificationUri = nullableString(root, "verificationUri"),
            checking = root.optBoolean("checking", false),
        )
    }

    /** Mirror a poll/start answer into the shared store without another GET. */
    fun applyCloudState(state: CloudAccountState) {
        if (cloud.state.value.data != null) {
            cloud.mutate { state }
        } else {
            cloud.refresh(force = true)
        }
    }

    // -------------------------------------------------------------- health

    private fun loadHealth(context: Context): HealthInfo {
        val result = BackendClient.health(BackendClient.storedToken(context))
            ?: throw IOException("The local server did not answer /api/health")
        return HealthInfo(
            version = nullableString(result, "version").orEmpty(),
            pid = result.optInt("pid", 0),
            uptimeMs = result.optLong("uptimeMs", 0L),
            startedAt = result.optLong("startedAt", 0L),
            engines = result.optInt("engines", 0),
        )
    }

    // -------------------------------------------------------------- updates

    private fun loadUpdates(context: Context): UpdateInfo {
        val root = requireJson("/api/updates/check?fresh=1", timeoutMs = 15_000)
        return UpdateInfo(
            current = root.optString("current"),
            install = root.optString("install"),
            channel = nullableString(root, "channel"),
            latest = nullableString(root, "latest"),
            available = root.optBoolean("available", false),
            releaseUrl = nullableString(root, "releaseUrl"),
            command = nullableString(root, "command"),
            restart = root.optBoolean("restart", false),
            appVersion = BuildConfig.VERSION_NAME,
        )
    }

    // -------------------------------------------------------------- backups

    internal fun loadBackupStatus(context: Context): BackupStatus {
        val root = requireJson("/api/workspace-backup/status")
        return BackupStatus(
            busy = root.optBoolean("busy", false),
            pendingRestore = root.optBoolean("pendingRestore", false),
            safetyCopyPath = nullableString(root, "safetyCopyPath"),
            lastRestoreId = nullableString(root, "lastRestoreId"),
            restarts = root.optBoolean("restarts", false),
        )
    }

    /**
     * Creates a password-protected workspace backup on the server, then downloads
     * it into the app cache so the Share Sheet can hand it to the person.
     */
    fun exportWorkspaceBackup(
        context: Context,
        password: String,
        onPhase: (BackupPhase) -> Unit,
        onProgress: (Long, Long) -> Unit,
    ): BackupExport {
        onPhase(BackupPhase.EXPORTING)
        val root = requireJsonPost(
            context,
            "/api/workspace-backup/export",
            JSONObject().put("password", password).put("clientState", JSONObject()).toString(),
            timeoutMs = 180_000,
        )
        val id = root.optString("id")
        if (id.isBlank()) throw IOException("The server did not name the backup it made.")
        val filename = root.optString("filename").ifBlank { "OpenMausBot-backup.ombbackup" }
        val bytes = root.optLong("bytes", 0L)
        onPhase(BackupPhase.DOWNLOADING)
        val target = File.createTempFile("OpenMausBot-", ".ombbackup", backupFolder(context))
        try {
            downloadBackup(context, id, target, bytes, onProgress)
            if (target.length() == 0L || (bytes > 0 && target.length() != bytes)) {
                throw IOException("The backup download was incomplete.")
            }
        } catch (error: Throwable) {
            target.delete()
            throw error
        }
        return BackupExport(file = target, filename = filename, bytes = target.length(), summary = root.optJSONObject("summary") ?: JSONObject())
    }

    private fun downloadBackup(context: Context, id: String, target: File, expected: Long, onProgress: (Long, Long) -> Unit) {
        var bearer: String? = null
        var attempt = 0
        while (true) {
            val connection = openConnection(context, "GET", "/api/workspace-backup/download/$id", null, bearer)
            try {
                val code = connection.responseCode
                if (code in 200..299) {
                    val total = connection.contentLengthLong.takeIf { it > 0 } ?: expected
                    target.outputStream().buffered().use { out ->
                        connection.inputStream.use { input ->
                            val buffer = ByteArray(64 * 1024)
                            var written = 0L
                            while (true) {
                                val read = input.read(buffer)
                                if (read < 0) break
                                out.write(buffer, 0, read)
                                written += read
                                onProgress(written, total)
                            }
                        }
                    }
                    return
                }
                val body = textOf(connection)
                if ((code == 401 || code == 403) && attempt == 0) {
                    bearer = BackendClient.ensureToken(context)
                    attempt += 1
                    continue
                }
                throw IOException(errorOf(body, code))
            } finally {
                connection.disconnect()
            }
        }
    }

    /**
     * Uploads a picked `.ombbackup` file to the server and returns the upload id.
     * The file is copied to the cache first so progress is deterministic and the
     * request always carries a content length (the route refuses a streaming
     * upload without one).
     */
    fun uploadBackup(context: Context, uri: Uri, onProgress: (Long, Long) -> Unit): String {
        val folder = backupFolder(context)
        val staged = File.createTempFile("upload-", ".ombbackup", folder)
        val total = copyToFile(context, uri, staged, onProgress)
        try {
            var bearer: String? = null
            var attempt = 0
            while (true) {
                val connection = openConnection(context, "POST", "/api/workspace-backup/upload", "application/octet-stream", bearer)
                try {
                    connection.setFixedLengthStreamingMode(total)
                    connection.doOutput = true
                    connection.outputStream.use { out ->
                        staged.inputStream().use { input ->
                            val buffer = ByteArray(64 * 1024)
                            while (true) {
                                val read = input.read(buffer)
                                if (read < 0) break
                                out.write(buffer, 0, read)
                            }
                        }
                    }
                    val code = connection.responseCode
                    val body = textOf(connection)
                    if (code in 200..299) {
                        val id = try {
                            JSONObject(body).optString("id")
                        } catch (_: Throwable) {
                            ""
                        }
                        if (id.isBlank()) throw IOException("The server did not accept the backup.")
                        return id
                    }
                    if ((code == 401 || code == 403) && attempt == 0) {
                        bearer = BackendClient.ensureToken(context)
                        attempt += 1
                        continue
                    }
                    throw IOException(errorOf(body, code))
                } finally {
                    connection.disconnect()
                }
            }
        } finally {
            staged.delete()
        }
    }

    /** Reads and decrypts the uploaded backup's summary; the server drops the upload afterwards. */
    fun previewBackup(context: Context, uploadId: String, password: String): RestorePreview {
        val root = requireJsonPost(
            context,
            "/api/workspace-backup/preview",
            JSONObject().put("id", uploadId).put("password", password).toString(),
            timeoutMs = 120_000,
        )
        return RestorePreview(id = root.optString("id"), summary = root.optJSONObject("summary") ?: JSONObject())
    }

    /** Commits the staged restore; the safety copy is what the server kept of the replaced data. */
    fun restoreBackup(context: Context, stagedId: String): RestoreResult {
        val root = requireJsonPost(
            context,
            "/api/workspace-backup/restore",
            JSONObject().put("id", stagedId).put("confirmation", "REPLACE").toString(),
            timeoutMs = 180_000,
        )
        return RestoreResult(
            restoreId = root.optString("restoreId"),
            restored = root.optBoolean("restored", true),
            safetyCopyPath = nullableString(root, "safetyCopyPath"),
            restarting = root.optBoolean("restarting", false),
        )
    }

    private fun backupFolder(context: Context): File {
        val folder = File(AppEnv(context).cacheDir, "diagnostics/backups")
        if (!folder.isDirectory) folder.mkdirs()
        return folder
    }

    private fun copyToFile(context: Context, uri: Uri, target: File, onProgress: (Long, Long) -> Unit): Long {
        val resolver = context.contentResolver
        val total = try {
            resolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getLong(0) else 0L
            } ?: 0L
        } catch (_: Throwable) {
            0L
        }
        val written: Long = try {
            resolver.openInputStream(uri)?.use { input ->
                target.outputStream().buffered().use { out ->
                    val buffer = ByteArray(64 * 1024)
                    var count = 0L
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        out.write(buffer, 0, read)
                        count += read
                        onProgress(count, total)
                    }
                    count
                }
            } ?: throw IOException("The picked file could not be opened.")
        } catch (t: Throwable) {
            target.delete()
            throw t
        }
        if (written <= 0L) {
            target.delete()
            throw IOException("The picked file is empty.")
        }
        return written
    }

    private fun routedJsonPost(context: Context, path: String, body: String, timeoutMs: Int): JSONObject {
        val result = SettingsApi.call(context, "POST", path, body, timeoutMs)
        if (!result.ok) throw IOException(result.error?.takeIf { it.isNotBlank() } ?: "HTTP ${result.code}")
        return try {
            JSONObject(result.body)
        } catch (_: Throwable) {
            throw IOException("Invalid JSON from $path")
        }
    }

    private fun requireJsonPost(context: Context, path: String, body: String, timeoutMs: Int): JSONObject {
        var bearer: String? = null
        var attempt = 0
        while (true) {
            val connection = openConnection(context, "POST", path, "application/json", bearer, timeoutMs)
            try {
                connection.doOutput = true
                connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                val code = connection.responseCode
                val text = textOf(connection)
                if (code in 200..299) {
                    return try {
                        JSONObject(text)
                    } catch (_: Throwable) {
                        throw IOException("Invalid JSON from $path")
                    }
                }
                if ((code == 401 || code == 403) && attempt == 0) {
                    bearer = BackendClient.ensureToken(context)
                    attempt += 1
                    continue
                }
                throw IOException(errorOf(text, code))
            } finally {
                connection.disconnect()
            }
        }
    }

    /**
     * The loopback connection for a request, authenticated exactly like
     * [SettingsApi.call]: owner trust when no token is attached, the paired
     * session token when the strict-server fallback is in use. The caller retries
     * once with a token after a 401/403.
     */
    private fun openConnection(
        context: Context,
        method: String,
        path: String,
        contentType: String?,
        bearer: String?,
        timeoutMs: Int = 180_000,
    ): HttpURLConnection = (URL(BackendClient.BASE + path).openConnection() as HttpURLConnection).apply {
        requestMethod = method
        connectTimeout = timeoutMs
        readTimeout = timeoutMs
        instanceFollowRedirects = false
        useCaches = false
        setRequestProperty("accept", "application/json")
        if (contentType != null) setRequestProperty("content-type", contentType)
        if (bearer != null) setRequestProperty("authorization", "Bearer $bearer")
    }

    private fun textOf(connection: HttpURLConnection): String = try {
        (if (connection.responseCode in 200..299) connection.inputStream else connection.errorStream)
            ?.bufferedReader()?.use { it.readText() }.orEmpty()
    } catch (_: Throwable) {
        ""
    }

    private fun errorOf(body: String, code: Int): String = try {
        JSONObject(body).optString("error").ifBlank { "HTTP $code" }
    } catch (_: Throwable) {
        body.take(240).ifBlank { "HTTP $code" }
    }

    private fun nullableDouble(row: JSONObject, key: String): Double? {
        if (!row.has(key) || row.isNull(key)) return null
        val value = row.optDouble(key, Double.NaN)
        return if (value.isNaN()) null else value
    }

    private fun nullableLong(row: JSONObject, key: String): Long? {
        if (!row.has(key) || row.isNull(key)) return null
        return row.optLong(key, -1L).takeIf { it >= 0L }
    }

    /** org.json's optString turns a JSON null into the string "null"; this is the real null. */
    private fun nullableString(row: JSONObject, key: String): String? {
        if (!row.has(key) || row.isNull(key)) return null
        return row.optString(key).ifBlank { null }
    }

    // -------------------------------------------------------------- pairings

    /**
     * One unused pairing code (`POST /api/auth/pairing`). The same route the web
     * Devices page uses for "pair another browser/device": the code is typed on
     * the other device, or its link is opened there, and the server hands that
     * device a session.
     */
    data class PairingOffer(
        val id: String,
        val code: String,
        val url: String?,
        val hint: String?,
        val expiresAt: Long,
        val phoneSecrets: Boolean,
    )

    data class PairingData(val offers: List<PairingOffer>)

    private fun loadPairing(context: Context): PairingData {
        val root = requireJson("/api/auth/pairing")
        val offers = ArrayList<PairingOffer>()
        root.optJSONArray("pairings")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                offers.add(parsePairing(root, row))
            }
        }
        return PairingData(offers)
    }

    private fun parsePairing(parent: JSONObject, row: JSONObject): PairingOffer = PairingOffer(
        id = row.optString("id").ifBlank { row.optString("code") },
        code = row.optString("code"),
        url = nullableString(row, "url") ?: nullableString(parent, "url"),
        hint = nullableString(row, "hint") ?: nullableString(parent, "hint"),
        expiresAt = row.optLong("expiresAt", parent.optLong("expiresAt", 0L)),
        phoneSecrets = row.optBoolean("phoneSecrets", parent.optBoolean("phoneSecrets", false)),
    )

    /** `GET /api/auth/pairing` — every open pairing code, as the web Devices page lists it. */
    val pairing = StateStore("settings-pairing", scope) { loadPairing(context()) }

    /** `POST /api/auth/pairing` — a new code another browser/device can pair with. */
    fun createPairing(context: Context, scopes: List<String>): PairingOffer {
        val body = JSONObject().put("scopes", JSONArray(scopes))
        val root = requireJsonPost(context, "/api/auth/pairing", body.toString(), timeoutMs = 25_000)
        return parsePairing(root, root)
    }

    /** `DELETE /api/auth/pairing/{id}` — cancel a code nobody used. */
    fun cancelPairing(context: Context, id: String): SettingsApi.Result =
        SettingsApi.call(context, "DELETE", "/api/auth/pairing/${Uri.encode(id)}")

    // --------------------------------------------------------- provider auth

    /**
     * One provider sign-in attempt on `/api/instances/{id}/auth/...`: a device code
     * (`grok`, `kimi`, `codex`, `cursor`…) or a pasted code from an authorization
     * page. Exactly the wire type the web `EngineSetup` panel drives.
     */
    data class ProviderAuthFlow(
        val phase: String,
        val flowId: String?,
        val userCode: String?,
        val authorizationUrl: String?,
        val expiresAt: Long,
        val reason: String?,
    ) {
        val waiting: Boolean get() = phase == "waiting" || phase == "verifying"
        val succeeded: Boolean get() = phase == "succeeded"
        val finished: Boolean get() = !waiting
    }

    private fun parseAuth(root: JSONObject): ProviderAuthFlow {
        val auth = root.optJSONObject("auth") ?: root
        val rawExpiry = auth.opt("expiresAt")
        val expiresAt = when (rawExpiry) {
            is Number -> rawExpiry.toLong()
            is String -> try {
                Instant.parse(rawExpiry).toEpochMilli()
            } catch (_: Throwable) {
                0L
            }
            else -> 0L
        }
        return ProviderAuthFlow(
            phase = auth.optString("phase", "waiting"),
            flowId = nullableString(auth, "flowId"),
            userCode = nullableString(auth, "userCode"),
            authorizationUrl = nullableString(auth, "authorizationUrl"),
            expiresAt = expiresAt,
            reason = nullableString(auth, "reason"),
        )
    }

    /** `POST /api/instances/{id}/auth/start` — begins the provider's own sign-in. */
    fun startProviderAuth(context: Context, instanceId: String): ProviderAuthFlow =
        parseAuth(routedJsonPost(context, "/api/instances/${Uri.encode(instanceId)}/auth/start", "{}", timeoutMs = 90_000))

    /** `GET /api/instances/{id}/auth/status?flowId=…` — the flow's current phase. */
    fun providerAuthStatus(context: Context, instanceId: String, flowId: String): ProviderAuthFlow =
        parseAuth(
            requireJson(
                "/api/instances/${Uri.encode(instanceId)}/auth/status?flowId=${Uri.encode(flowId)}",
                timeoutMs = 30_000,
            ),
        )

    /** `POST /api/instances/{id}/auth/cancel` — abandons a flow still waiting. */
    fun cancelProviderAuth(context: Context, instanceId: String, flowId: String): SettingsApi.Result =
        SettingsApi.call(
            context,
            "POST",
            "/api/instances/${Uri.encode(instanceId)}/auth/cancel",
            JSONObject().put("flowId", flowId).toString(),
            timeoutMs = 30_000,
        )

    /** `POST /api/instances/{id}/auth/complete` — a pasted code for the paste-code sign-in method. */
    fun completeProviderAuth(context: Context, instanceId: String, flowId: String, code: String): ProviderAuthFlow {
        routedJsonPost(
            context,
            "/api/instances/${Uri.encode(instanceId)}/auth/complete",
            JSONObject().put("flowId", flowId).put("code", code).toString(),
            timeoutMs = 90_000,
        )
        return ProviderAuthFlow(
            phase = "succeeded",
            flowId = flowId,
            userCode = null,
            authorizationUrl = null,
            expiresAt = 0L,
            reason = null,
        )
    }

    /** `POST /api/instances/{id}/auth/sign-out` — forget a signed-in account. */
    fun signOutProvider(context: Context, instanceId: String): SettingsApi.Result =
        SettingsApi.call(context, "POST", "/api/instances/${Uri.encode(instanceId)}/auth/sign-out", "{}", timeoutMs = 30_000)

    // --------------------------------------------------------------- provider CLI

    /** `GET /api/cli-candidates?name=…` — binaries the server found for this engine. */
    fun cliCandidates(context: Context, cliDefault: String?): List<String> {
        val root = requireJson("/api/cli-candidates?name=${Uri.encode(cliDefault.orEmpty())}")
        val out = ArrayList<String>()
        root.optJSONArray("candidates")?.let { array ->
            for (index in 0 until array.length()) {
                val value = array.optString(index)
                if (value.isNotBlank()) out.add(value)
            }
        }
        return out
    }

    data class CliProbe(val ok: Boolean, val message: String?)

    /** `POST /api/cli-test` — runs `--version` on the binary before it is saved, the web "Set CLI" probe. */
    fun cliTest(context: Context, cli: String, driver: String): CliProbe {
        val root = routedJsonPost(
            context,
            "/api/cli-test",
            JSONObject().put("cli", cli).put("driver", driver).toString(),
            timeoutMs = 60_000,
        )
        val message = nullableString(root, "error")
            ?: nullableString(root, "version")
            ?: nullableString(root, "detail")
        return CliProbe(root.optBoolean("ok", false), message)
    }

    /** `PATCH /api/instances/{id} {cli}` — saves the chosen engine binary. */
    fun setProviderCli(context: Context, instanceId: String, cli: String): SettingsApi.Result =
        SettingsApi.call(
            context,
            "PATCH",
            "/api/instances/${Uri.encode(instanceId)}",
            JSONObject().put("cli", cli).toString(),
            timeoutMs = 30_000,
        )

    // ------------------------------------------------------------ usage traces

    /** The window the traces list and the CSV export cover: 7 or 30 days, kept in step with Spending. */
    @Volatile
    var traceWindowDays: Int = 30
        private set

    fun setTraceWindow(days: Int) {
        val next = if (days <= 7) 7 else 30
        if (next == traceWindowDays) return
        traceWindowDays = next
        traces.refresh(force = true)
        insights.refresh(force = true)
    }

    private fun traceRange(): Pair<String, String> {
        val to = LocalDate.now()
        val from = to.minusDays((traceWindowDays - 1).toLong())
        return from.toString() to to.toString()
    }

    data class TraceTotals(
        val tokens: Long,
        val input: Long,
        val output: Long,
        val durationMs: Long,
        val steps: Int,
        val errors: Int,
        val costUsd: Double?,
    )

    /** One run in the traces list (`GET /api/usage/traces` roots). */
    data class TraceRootRow(
        val id: String,
        val title: String,
        val source: String,
        val startedAt: Long,
        val endedAt: Long?,
        val durationMs: Long,
        val timed: Boolean,
        val running: Boolean,
        val botNames: List<String>,
        val tokens: Long,
        val input: Long,
        val output: Long,
        val errors: Int,
        val costUsd: Double?,
        val usageStatus: String,
    )

    data class TracesData(
        val fromDay: String,
        val toDay: String,
        val totals: TraceTotals,
        val roots: List<TraceRootRow>,
        val next: Int?,
    )

    private fun parseTraceRoot(row: JSONObject): TraceRootRow {
        val bots = ArrayList<String>()
        row.optJSONArray("bots")?.let { array ->
            for (index in 0 until array.length()) {
                val bot = array.optJSONObject(index) ?: continue
                val name = bot.optString("name").ifBlank { bot.optString("id") }
                if (name.isNotBlank()) bots.add(name)
            }
        }
        return TraceRootRow(
            id = row.optString("id"),
            title = row.optString("title"),
            source = row.optString("source"),
            startedAt = row.optLong("startedAt", 0L),
            endedAt = nullableLong(row, "endedAt"),
            durationMs = row.optLong("durationMs", 0L),
            timed = row.optBoolean("timed", false),
            running = row.optBoolean("running", false),
            botNames = bots,
            tokens = row.optLong("tokens", 0L),
            input = row.optLong("input", 0L),
            output = row.optLong("output", 0L),
            errors = row.optInt("errors", 0),
            costUsd = nullableDouble(row, "costUsd"),
            usageStatus = row.optString("usageStatus", ""),
        )
    }

    private fun loadTraces(context: Context): TracesData {
        val (from, to) = traceRange()
        val root = requireJson("/api/usage/traces?from=$from&to=$to&limit=50", timeoutMs = 30_000)
        val roots = ArrayList<TraceRootRow>()
        root.optJSONArray("roots")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                roots.add(parseTraceRoot(row))
            }
        }
        val totals = root.optJSONObject("totals") ?: JSONObject()
        return TracesData(
            fromDay = root.optString("from", from).take(10),
            toDay = root.optString("to", to).take(10),
            totals = TraceTotals(
                tokens = totals.optLong("tokens", 0L),
                input = totals.optLong("input", 0L),
                output = totals.optLong("output", 0L),
                durationMs = totals.optLong("durationMs", 0L),
                steps = totals.optInt("steps", 0),
                errors = totals.optInt("errors", 0),
                costUsd = nullableDouble(totals, "costUsd"),
            ),
            roots = roots,
            next = if (root.has("next") && !root.isNull("next")) root.optInt("next") else null,
        )
    }

    /** `GET /api/usage/traces` — the window's runs (offset 0, 50 per page). */
    val traces = StateStore("settings-traces", scope) { loadTraces(context()) }

    data class TracesChunk(val roots: List<TraceRootRow>, val next: Int?)

    /** The next page of runs, appended by the page (the store keeps the first page). */
    fun moreTraces(context: Context, offset: Int): TracesChunk {
        val (from, to) = traceRange()
        val root = requireJson("/api/usage/traces?from=$from&to=$to&offset=$offset&limit=50", timeoutMs = 30_000)
        val out = ArrayList<TraceRootRow>()
        root.optJSONArray("roots")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                out.add(parseTraceRoot(row))
            }
        }
        val next = if (root.has("next") && !root.isNull("next")) root.optInt("next") else null
        return TracesChunk(out, next)
    }

    data class TraceStepRow(
        val id: String,
        val startedAt: Long,
        val endedAt: Long?,
        val tokenTotal: Long,
        val contextTokens: Long,
    )

    data class TraceTurnRow(
        val id: String,
        val botName: String,
        val model: String,
        val driverKind: String,
        val status: String,
        val startedAt: Long,
        val endedAt: Long?,
        val durationMs: Long,
        val input: Long,
        val output: Long,
        val cachedInput: Long,
        val contextTokens: Long,
        val costUsd: Double?,
        val steps: List<TraceStepRow>,
    )

    data class TraceDetail(val root: TraceRootRow, val turns: List<TraceTurnRow>)

    /** `GET /api/usage/traces/{id}?at=…` — one run's turns and steps. */
    fun loadTraceDetail(context: Context, id: String, at: Long): TraceDetail {
        val path = "/api/usage/traces/${Uri.encode(id)}" + if (at > 0) "?at=$at" else ""
        val root = requireJson(path, timeoutMs = 30_000)
        val rootRow = root.optJSONObject("root")?.let(::parseTraceRoot)
            ?: throw IOException("The server did not return the run.")
        val turns = ArrayList<TraceTurnRow>()
        root.optJSONArray("turns")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                val tokens = row.optJSONObject("tokens") ?: JSONObject()
                val steps = ArrayList<TraceStepRow>()
                row.optJSONArray("children")?.let { children ->
                    for (childIndex in 0 until children.length()) {
                        val child = children.optJSONObject(childIndex) ?: continue
                        val childTokens = child.optJSONObject("tokens") ?: JSONObject()
                        steps.add(
                            TraceStepRow(
                                id = child.optString("id"),
                                startedAt = child.optLong("startedAt", 0L),
                                endedAt = nullableLong(child, "endedAt"),
                                tokenTotal = childTokens.optLong("input", 0L) + childTokens.optLong("output", 0L),
                                contextTokens = child.optLong("contextTokens", 0L),
                            ),
                        )
                    }
                }
                val started = row.optLong("startedAt", 0L)
                val ended = nullableLong(row, "endedAt")
                turns.add(
                    TraceTurnRow(
                        id = row.optString("id"),
                        botName = row.optString("botName"),
                        model = row.optString("model"),
                        driverKind = row.optString("driverKind"),
                        status = row.optString("status"),
                        startedAt = started,
                        endedAt = ended,
                        durationMs = if (ended != null) (ended - started).coerceAtLeast(0L) else 0L,
                        input = tokens.optLong("input", 0L),
                        output = tokens.optLong("output", 0L),
                        cachedInput = tokens.optLong("cachedInput", 0L),
                        contextTokens = row.optLong("contextTokens", 0L),
                        costUsd = nullableDouble(row, "costUsd"),
                        steps = steps,
                    ),
                )
            }
        }
        return TraceDetail(rootRow, turns)
    }

    /** The window's totals from `GET /api/usage/insights`: what the "cost insights" block shows. */
    data class UsageInsightsData(
        val fromDay: String,
        val toDay: String,
        val turns: Long,
        val activeDays: Long,
        val days: Long,
        val errors: Long,
        val input: Long,
        val output: Long,
        val durationMs: Long,
        val costUsd: Double?,
        val unpriced: Long,
    )

    private fun loadInsights(context: Context): UsageInsightsData {
        val (from, to) = traceRange()
        val zone = try {
            java.util.TimeZone.getDefault().id
        } catch (_: Throwable) {
            "UTC"
        }
        val root = requireJson("/api/usage/insights?from=$from&to=$to&tz=${Uri.encode(zone)}", timeoutMs = 30_000)
        val totals = root.optJSONObject("totals") ?: JSONObject()
        return UsageInsightsData(
            fromDay = root.optString("from", from),
            toDay = root.optString("to", to),
            turns = totals.optLong("turns", 0L),
            activeDays = totals.optLong("activeDays", 0L),
            days = totals.optLong("days", 0L),
            errors = totals.optLong("errors", 0L),
            input = totals.optLong("input", 0L),
            output = totals.optLong("output", 0L),
            durationMs = totals.optLong("durationMs", 0L),
            costUsd = nullableDouble(totals, "costUsd"),
            unpriced = totals.optLong("unpriced", 0L),
        )
    }

    /** `GET /api/usage/insights` — the same window's cost/token totals. */
    val insights = StateStore("settings-insights", scope) { loadInsights(context()) }

    /**
     * `GET /api/usage.csv` — the same CSV the web "Export" link downloads, written
     * into the FileProvider's `diagnostics/` cache folder so the Share Sheet can
     * hand it to the person.
     */
    fun exportUsageCsv(context: Context): File {
        val (from, to) = traceRange()
        val result = SettingsApi.call(context, "GET", "/api/usage.csv?from=$from&to=$to", timeoutMs = 30_000)
        if (!result.ok) throw IOException(result.error?.takeIf { it.isNotBlank() } ?: "HTTP ${result.code}")
        val folder = File(AppEnv(context).cacheDir, "diagnostics")
        if (!folder.isDirectory) folder.mkdirs()
        val file = File.createTempFile("usage-$from-$to-", ".csv", folder)
        try {
            file.writeText(result.body, Charsets.UTF_8)
        } catch (error: Throwable) {
            file.delete()
            throw error
        }
        return file
    }

    /** Reads a file the system picker returned (a theme export, for import). */
    fun readPickedText(context: Context, uri: Uri): String = try {
        context.contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
            ?: throw IOException("The picked file could not be read.")
    } catch (t: Throwable) {
        throw IOException(t.message ?: "The picked file could not be read.")
    }

    // ------------------------------------------------------- linked managers

    /** One linked password manager's status, as `GET /api/logins` reports it. */
    data class VaultManager(
        val connected: Boolean,
        val message: String?,
        val vaults: List<String>,
        val items: Int,
        val server: String?,
        val account: String?,
    )

    data class LoginsData(
        val onePassword: VaultManager,
        val bitwarden: VaultManager,
        val bitwardenSecrets: VaultManager,
    )

    private fun parseManager(row: JSONObject?): VaultManager {
        if (row == null) return VaultManager(false, null, emptyList(), 0, null, null)
        val vaults = ArrayList<String>()
        row.optJSONArray("vaults")?.let { array ->
            for (index in 0 until array.length()) {
                val vault = array.optJSONObject(index) ?: continue
                val title = vault.optString("title").ifBlank { vault.optString("name").ifBlank { vault.optString("id") } }
                if (title.isNotBlank()) vaults.add(title)
            }
        }
        return VaultManager(
            connected = row.optBoolean("connected", false),
            message = nullableString(row, "error") ?: nullableString(row, "message"),
            vaults = vaults,
            items = row.optInt("items", 0),
            server = nullableString(row, "server"),
            account = nullableString(row, "account"),
        )
    }

    private fun loadLogins(context: Context): LoginsData {
        val root = requireJson("/api/logins")
        return LoginsData(
            onePassword = parseManager(root.optJSONObject("onePassword")),
            bitwarden = parseManager(root.optJSONObject("bitwarden")),
            bitwardenSecrets = parseManager(root.optJSONObject("bitwardenSecrets")),
        )
    }

    /** `GET /api/logins` — the linked password managers, beside the Vault's own secrets. */
    val logins = StateStore("settings-logins", scope) { loadLogins(context()) }

    /** `POST /api/logins/1password {token}` — a 1Password service-account token (`ops_…`). */
    fun connectOnePassword(context: Context, token: String): SettingsApi.Result =
        SettingsApi.call(context, "POST", "/api/logins/1password", JSONObject().put("token", token).toString(), timeoutMs = 40_000)

    fun disconnectOnePassword(context: Context): SettingsApi.Result =
        SettingsApi.call(context, "DELETE", "/api/logins/1password")

    fun refreshOnePassword(context: Context): SettingsApi.Result =
        SettingsApi.call(context, "POST", "/api/logins/1password/refresh", "{}", timeoutMs = 60_000)

    /** `POST /api/logins/bitwarden {serverUrl, clientId, clientSecret, password}`. */
    fun connectBitwarden(
        context: Context,
        serverUrl: String,
        clientId: String,
        clientSecret: String,
        password: String,
    ): SettingsApi.Result = SettingsApi.call(
        context,
        "POST",
        "/api/logins/bitwarden",
        JSONObject()
            .put("serverUrl", serverUrl)
            .put("clientId", clientId)
            .put("clientSecret", clientSecret)
            .put("password", password)
            .toString(),
        timeoutMs = 90_000,
    )

    fun disconnectBitwarden(context: Context): SettingsApi.Result =
        SettingsApi.call(context, "DELETE", "/api/logins/bitwarden")

    fun refreshBitwarden(context: Context): SettingsApi.Result =
        SettingsApi.call(context, "POST", "/api/logins/bitwarden/refresh", "{}", timeoutMs = 90_000)

    /** `POST /api/logins/bitwarden-secrets {serverUrl, accessToken}`. */
    fun connectBitwardenSecrets(context: Context, serverUrl: String, accessToken: String): SettingsApi.Result =
        SettingsApi.call(
            context,
            "POST",
            "/api/logins/bitwarden-secrets",
            JSONObject().put("serverUrl", serverUrl).put("accessToken", accessToken).toString(),
            timeoutMs = 90_000,
        )

    fun disconnectBitwardenSecrets(context: Context): SettingsApi.Result =
        SettingsApi.call(context, "DELETE", "/api/logins/bitwarden-secrets")

    fun refreshBitwardenSecrets(context: Context): SettingsApi.Result =
        SettingsApi.call(context, "POST", "/api/logins/bitwarden-secrets/refresh", "{}", timeoutMs = 90_000)

    // ---------------------------------------------------------- custom themes

    data class ThemeRow(val id: String, val name: String, val files: Int, val inUse: Boolean)

    data class ThemeHistoryRow(val index: Int, val at: Long, val kind: String, val name: String?)

    data class ThemesData(val activeId: String?, val themes: List<ThemeRow>, val history: List<ThemeHistoryRow>)

    private fun loadThemes(context: Context): ThemesData {
        val root = requireJson("/api/themes")
        val active = nullableString(root, "active")
        val themes = ArrayList<ThemeRow>()
        root.optJSONArray("themes")?.let { array ->
            for (index in 0 until array.length()) {
                val row = array.optJSONObject(index) ?: continue
                val id = row.optString("id")
                if (id.isBlank()) continue
                themes.add(
                    ThemeRow(
                        id = id,
                        name = row.optString("name").ifBlank { id },
                        files = row.optJSONArray("assets")?.length() ?: 0,
                        inUse = id == active,
                    ),
                )
            }
        }
        val history = ArrayList<ThemeHistoryRow>()
        try {
            val historyRoot = requireJson("/api/themes/history")
            historyRoot.optJSONArray("items")?.let { array ->
                for (index in 0 until array.length()) {
                    val row = array.optJSONObject(index) ?: continue
                    val at = try {
                        Instant.parse(row.optString("at")).toEpochMilli()
                    } catch (_: Throwable) {
                        0L
                    }
                    history.add(
                        ThemeHistoryRow(
                            index = row.optInt("index", 0),
                            at = at,
                            kind = row.optString("kind"),
                            name = nullableString(row, "name"),
                        ),
                    )
                }
            }
        } catch (_: Throwable) {
            // The history is a convenience; a build without it still lists themes.
        }
        return ThemesData(active, themes, history)
    }

    /** `GET /api/themes` — the person's saved themes and which one is worn now. */
    val themes = StateStore("settings-themes", scope) { loadThemes(context()) }

    /** `GET /api/themes/{id}` — one theme file, as the editor needs it. */
    fun themeFile(context: Context, id: String): JSONObject {
        val root = requireJson("/api/themes/${Uri.encode(id)}")
        return root.optJSONObject("theme") ?: root
    }

    /** `PUT /api/themes/{id}` — creates a theme or saves an edit (`{theme:{name,css,canvas,accent}}`). */
    fun saveTheme(
        context: Context,
        id: String,
        name: String,
        css: String?,
        canvas: String?,
        accent: String?,
    ): SettingsApi.Result {
        val theme = JSONObject().put("name", name.trim())
        if (!css.isNullOrBlank()) theme.put("css", css)
        if (!canvas.isNullOrBlank()) theme.put("canvas", canvas)
        if (!accent.isNullOrBlank()) theme.put("accent", accent)
        return SettingsApi.call(
            context,
            "PUT",
            "/api/themes/${Uri.encode(id)}",
            JSONObject().put("theme", theme).toString(),
            timeoutMs = 30_000,
        )
    }

    fun deleteTheme(context: Context, id: String): SettingsApi.Result =
        SettingsApi.call(context, "DELETE", "/api/themes/${Uri.encode(id)}")

    /** `POST /api/themes/import` — a theme export file (`*.mausbot-theme.json`). */
    fun importTheme(context: Context, json: String): SettingsApi.Result =
        SettingsApi.call(context, "POST", "/api/themes/import", json, timeoutMs = 30_000)

    /** `GET /api/themes/{id}/export` — the export JSON, shared as a file or re-imported for undo. */
    fun exportTheme(context: Context, id: String): String {
        val result = SettingsApi.call(context, "GET", "/api/themes/${Uri.encode(id)}/export", timeoutMs = 30_000)
        if (!result.ok) throw IOException(result.error?.takeIf { it.isNotBlank() } ?: "HTTP ${result.code}")
        return result.body
    }

    /** `PUT /api/themes/active {id}` — wear a theme, or `null` to take it off. */
    fun useTheme(context: Context, id: String?): SettingsApi.Result {
        val body = JSONObject()
        if (id == null) body.put("id", JSONObject.NULL) else body.put("id", id)
        return SettingsApi.call(context, "PUT", "/api/themes/active", body.toString(), timeoutMs = 30_000)
    }

    /** `POST /api/themes/history {index}` — go back to how the app looked after that change. */
    fun restoreThemeHistory(context: Context, index: Int): SettingsApi.Result =
        SettingsApi.call(context, "POST", "/api/themes/history", JSONObject().put("index", index).toString())

    /** `POST /api/themes/{id}/duplicate {name}` — a copy the person can edit. */
    fun duplicateTheme(context: Context, id: String, name: String): SettingsApi.Result =
        SettingsApi.call(
            context,
            "POST",
            "/api/themes/${Uri.encode(id)}/duplicate",
            JSONObject().put("name", name).toString(),
            timeoutMs = 30_000,
        )

    /** `GET /api/themes/{id}/assets` fetched lazily is not needed: the theme file carries its CSS. */

    // ----------------------------------------------------- move / organization

    /**
     * `GET /api/cloud-move` — this server build answers `410` with its own copy:
     * the old desktop "Copy this computer" flow is retired, and the move to My
     * Cloud is the desktop app's own bridge, so the Android server has nothing to
     * call here. Reading the answer keeps the native page truthful about it.
     */
    fun cloudMoveRefusal(context: Context): String = try {
        val result = SettingsApi.call(context, "GET", "/api/cloud-move", timeoutMs = 15_000)
        JSONObject(result.body).optString("error").ifBlank { result.error ?: "" }
    } catch (_: Throwable) {
        ""
    }

    /** `GET /api/org-library` — the organization's shared package library, when the place belongs to one. */
    data class OrgData(val organization: String?, val packages: Int, val reachable: Boolean)

    private fun loadOrg(context: Context): OrgData {
        val root = requireJson("/api/org-library", timeoutMs = 20_000)
        return OrgData(
            organization = nullableString(root, "organization"),
            packages = root.optJSONArray("packages")?.length() ?: 0,
            reachable = true,
        )
    }

    /** `GET /api/org-library` — null organization when this place is not a team place. */
    val org = StateStore("settings-org", scope) { loadOrg(context()) }

    // ---------------------------------------------------------------- shapes

    data class VaultSecretRow(
        val id: String,
        val name: String,
        val bots: String,
        val source: String,
        val createdAt: Long,
        val updatedAt: Long,
        val lastUsedAt: Long?,
        val refOnly: Boolean,
    )

    data class VaultData(
        val secrets: List<VaultSecretRow>,
        val linkedCount: Int,
        val loginsCount: Int,
        val onePasswordConnected: Boolean,
        val bitwardenConnected: Boolean,
    )

    data class PairedSessionRow(
        val id: String,
        val label: String,
        val createdAt: Long,
        val lastSeenAt: Long?,
        val source: String,
        val scopes: List<String>,
        val current: Boolean,
    )

    data class SessionsData(val rows: List<PairedSessionRow>)

    data class UsageGroupRow(
        val key: String,
        val label: String,
        val turns: Int,
        val input: Long,
        val output: Long,
        val cachedInput: Long,
        val costUsd: Double?,
        val estimatedUsd: Double?,
        val unpriced: Int,
        val barTokens: Long?,
    ) {
        val tokens: Long get() = input + output
    }

    data class SpendBudget(
        val month: String,
        val monthlyUsd: Double,
        val spentUsd: Double,
        val percent: Double,
        val warnAtPercent: Int,
        val warn: Boolean,
        val exceeded: Boolean,
    )

    data class CapsLimits(
        val dailyUsd: Double? = null,
        val monthlyUsd: Double? = null,
        val dailyTokens: Long? = null,
        val monthlyTokens: Long? = null,
    ) {
        val isEmpty: Boolean get() = dailyUsd == null && monthlyUsd == null && dailyTokens == null && monthlyTokens == null
    }

    data class UsageCapState(
        val id: String,
        val scope: String,
        val botId: String?,
        val period: String,
        val unit: String,
        val limit: Double,
        val used: Double,
        val percent: Double,
        val warn: Boolean,
        val reached: Boolean,
        val periodKey: String,
        val resetsAt: Long,
    )

    data class UsageCapsData(
        val stops: String,
        val savedStops: String,
        val server: CapsLimits,
        val bots: Map<String, CapsLimits>,
        val caps: List<UsageCapState>,
        val envStopsLocked: Boolean,
        val envServerLocked: Set<String>,
    )

    data class UsageData(
        val fromDay: String,
        val toDay: String,
        val groupBy: String,
        val groups: List<UsageGroupRow>,
        val totalTurns: Int,
        val totalUnpriced: Int,
        val totalCostUsd: Double,
        val totalTokens: Long,
        val budget: SpendBudget?,
        val caps: UsageCapsData?,
        val notBilledUsd: Double,
        val notBilledTurns: Int,
        val currency: String,
    )

    data class CloudAccountState(
        val status: String,
        val message: String?,
        val email: String?,
        val accountId: String?,
        val plan: String?,
        val tier: String?,
        val lastPlanTier: String?,
        val deviceId: String?,
        val enrollmentCode: String?,
        val enrollmentExpiresAt: Long,
        val verificationUri: String?,
        val checking: Boolean,
    ) {
        val signedIn: Boolean get() = status == "connected" || status == "signed-in" || status == "signed_in"
        val connecting: Boolean get() = status == "connecting"
        val needsAttention: Boolean get() = status == "reauth-required" || status == "reauth_required"
        val unavailable: Boolean get() = status == "unavailable"
    }

    data class HealthInfo(
        val version: String,
        val pid: Int,
        val uptimeMs: Long,
        val startedAt: Long,
        val engines: Int,
    )

    data class UpdateInfo(
        val current: String,
        val install: String,
        val channel: String?,
        val latest: String?,
        val available: Boolean,
        val releaseUrl: String?,
        val command: String?,
        val restart: Boolean,
        val appVersion: String,
    )

    data class BackupStatus(
        val busy: Boolean,
        val pendingRestore: Boolean,
        val safetyCopyPath: String?,
        val lastRestoreId: String?,
        val restarts: Boolean,
    )

    data class BackupExport(val file: File, val filename: String, val bytes: Long, val summary: JSONObject)

    data class RestorePreview(val id: String, val summary: JSONObject)

    data class RestoreResult(val restoreId: String, val restored: Boolean, val safetyCopyPath: String?, val restarting: Boolean)

    enum class BackupPhase { EXPORTING, DOWNLOADING }

    // ------------------------------------------------------------- utilities

    /** "2h 5m", "14m", "40s" from a duration in milliseconds. */
    fun uptimeText(ms: Long): String {
        val seconds = (ms / 1000).coerceAtLeast(0)
        val minutes = seconds / 60
        return when {
            minutes < 1 -> "${seconds}s"
            minutes < 60 -> "${minutes}m"
            else -> "${minutes / 60}h ${minutes % 60}m"
        }
    }

    fun formatUsd(value: Double?): String = when {
        value == null -> "-"
        value >= 100 -> String.format(java.util.Locale.US, "$%.0f", value)
        value >= 1 -> String.format(java.util.Locale.US, "$%.2f", value)
        value > 0 -> String.format(java.util.Locale.US, "$%.3f", value)
        else -> "$0.00"
    }

    fun formatTokens(value: Long): String = when {
        value >= 1_000_000 -> String.format(java.util.Locale.US, "%.1fM", value / 1_000_000.0)
        value >= 10_000 -> String.format(java.util.Locale.US, "%.0fK", value / 1_000.0)
        value >= 1_000 -> String.format(java.util.Locale.US, "%.1fK", value / 1_000.0)
        else -> value.toString()
    }

    fun formatDay(ms: Long): String = try {
        java.text.SimpleDateFormat("yyyy-MM-dd HH:mm", java.util.Locale.getDefault()).format(java.util.Date(ms))
    } catch (_: Throwable) {
        "-"
    }

    fun formatTimeAgo(ms: Long): String {
        if (ms <= 0L) return "-"
        val diff = System.currentTimeMillis() - ms
        val minutes = diff / 60_000
        return when {
            minutes < 1 -> "just now"
            minutes < 60 -> "${minutes}m ago"
            minutes < 60 * 24 -> "${minutes / 60}h ago"
            else -> "${minutes / (60 * 24)}d ago"
        }
    }
}
