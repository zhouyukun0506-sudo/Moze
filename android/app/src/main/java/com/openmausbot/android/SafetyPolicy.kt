package com.openmausbot.android

import android.content.Context
import android.os.Environment
import android.os.Build
import android.os.storage.StorageManager
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * The security boundary behind the Phone File Organizer and every AI-driven
 * phone action.
 *
 * Design: the app's own [AppEnv.filesDir] workspaces are always writable.
 * Anything else (shared storage, a SAF folder) is only reachable after the
 * user granted it through a standard Android flow, and even a granted
 * All-Files access never lifts the hard deny-list below.
 *
 * The policy persists at `<filesDir>/safety-policy.json` so the Control Center
 * and the `:harness` MCP tools read exactly the same scopes.
 */
class SafetyPolicy(private val context: Context) {

    enum class Mode(val wire: String) { CONFIRM("confirm"), ALLOW_AUTHORIZED("allow-authorized"), READ_ONLY("read-only") }

    data class Decision(val allowed: Boolean, val reason: String)

    private val policyFile = File(context.filesDir, POLICY_NAME)

    /** SAF tree URIs the user granted via OpenDocumentTree, persisted as strings. */
    private val safGrants = LinkedHashSet<String>()

    /** True only when the user turned All-Files on in system settings AND it is actually held. */
    @Volatile var allFilesEnabled: Boolean = false
        private set

    @Volatile internal var mediaGrants = MediaGrants()
        private set

    /** Existing path gate. Separate from the richer display-only media state. */
    @Volatile var mediaReadGranted: Boolean = false
        private set

    @Volatile private var sharedRoots: List<String> = emptyList()

    /** Mode for operations outside <filesDir>/workspaces. */
    @Volatile var outsideMode: Mode = Mode.CONFIRM
        private set

    init {
        load()
        refreshAllFiles()
        refreshMediaRead()
    }

    // ------------------------------------------------------------- paths

    /** Always-writable root: the app's workspaces (and its own trash). */
    fun workspacesRoot(): File = AppEnv(context).workspacesDir

    /** Reversible-delete target: <filesDir>/workspaces/.trash/<ts>_<name>. */
    fun trashRoot(): File = File(workspacesRoot(), TRASH_DIR)

    /** Public folders the organizer may browse when media permissions are granted. */
    fun defaultPublicFolders(): List<File> = listOf(
        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS),
        Environment.getExternalStorageDirectory(),
    )

    // ------------------------------------------------------------ deny-list

    /**
     * Hard protected paths: never readable, never writable, not even with
     * All-Files granted. Prefix-matched against the canonical path.
     */
    private val denyPrefixes: List<String> = listOf(
        "/system", "/vendor", "/product", "/odm", "/proc", "/sys", "/dev",
        "/data/data", "/data/user/0", "/data/app", "/data/misc", "/data/system",
        "/data/local", "/data/local/tmp", "/data/adb", "/system_ext",
        // Other apps' sandboxes on every profile.
        "/Android/data", "/Android/obb", "/Android/sandbox",
        "/storage/emulated/0/Android/data", "/storage/emulated/0/Android/obb",
    )

    /** Credential material inside the app's own dirs: never exposed via MCP. */
    private val credentialNames: List<String> = listOf(
        "server-auth.json", "device-bridge.json", "safety-policy.json", "status.json",
    )

    private val credentialPrefixes: List<String> = listOf(".credentials", ".credentials-")

    /** Returns a Decision for any filesystem path. */
    fun check(path: File, write: Boolean): Decision {
        val canonical = try {
            path.canonicalPath
        } catch (_: Throwable) {
            path.absolutePath
        }
        // Our own sandbox first: the deny-list below protects system paths and
        // *other* apps' data, but `/data/data` and `/data/user/0` also prefix
        // this app's own dirs. Checking the deny-list first made every path in
        // our own data dir "protected" — including uploaded attachments the
        // model is told to read (`<attached-file path=...>`) and the app's
        // workspaces (the comment below always claimed those were fine).
        val ownData = context.dataDir.canonicalPath
        if (canonical.startsWith("$ownData/") || canonical == ownData) {
            // Inside our own sandbox: workspaces are always fine, credentials never are.
            if (credentialFileCheck(canonical) != null) {
                return Decision(false, "blocked_by_safety_policy: credentials are never exposed")
            }
            val workspaces = workspacesRoot().canonicalPath
            val trash = trashRoot().canonicalPath
            if (canonical == workspaces || canonical.startsWith("$workspaces/") ||
                canonical == trash || canonical.startsWith("$trash/")
            ) {
                return Decision(true, "workspace")
            }
            // Uploaded chat attachments are user content the model is told to
            // read (`<attached-file path=...>` / `<attached-image ...>`). They
            // are read-only here; the server itself writes them.
            val attachments = File(context.filesDir, "omb-data/attachments").canonicalPath
            val originals = File(context.filesDir, "omb-data/attachment-originals").canonicalPath
            if (canonical.startsWith("$attachments/") || canonical.startsWith("$originals/")) {
                return if (write) {
                    Decision(false, "blocked_by_safety_policy: attachments are read-only")
                } else {
                    Decision(true, "attachment")
                }
            }
            // Everything else in our own sandbox (config, databases, logs, bot
            // state) is not the organizer's to expose.
            return Decision(false, "blocked_by_safety_policy: app-internal files are not available to tools")
        }
        for (prefix in denyPrefixes) {
            if (canonical == prefix || canonical.startsWith("$prefix/")) {
                return Decision(false, "blocked_by_safety_policy: $canonical is protected")
            }
        }
        if (credentialFileCheck(canonical) != null) {
            return Decision(false, "blocked_by_safety_policy: credentials are never exposed")
        }
        // Shared storage / SAF scopes below.
        if (canonical.startsWith("${workspacesRoot().canonicalPath}/")) return Decision(true, "workspace")
        val grant = grantedScopeFor(canonical, write)
        if (grant != null) {
            if (write && outsideMode == Mode.READ_ONLY) {
                return Decision(false, "read_only_mode")
            }
            return Decision(true, grant)
        }
        return Decision(false, "no_authorized_scope")
    }

    private fun credentialFileCheck(canonical: String): String? {
        val name = canonical.substringAfterLast('/')
        if (credentialNames.any { name == it }) return "credential"
        if (credentialPrefixes.any { name.startsWith(it) || canonical.contains("/$it") }) return "credential"
        // SharedPreferences XML is private state (.SharedPreferences*).
        if (canonical.contains("/shared_prefs/")) return "credential"
        return null
    }

    // ------------------------------------------------------------- scopes

    /** Adds a persisted SAF folder grant (called after takePersistableUriPermission). */
    fun addSafGrant(uri: String) {
        safGrants.add(uri)
        save()
    }

    fun removeSafGrant(uri: String) {
        safGrants.remove(uri)
        save()
    }

    fun safGrantsList(): List<String> = safGrants.toList()

    private fun grantedScopeFor(canonical: String, write: Boolean): String? {
        val sharedRoot = sharedRoots.firstOrNull { canonical == it || canonical.startsWith("$it/") }
        if (sharedRoot != null) {
            val relative = canonical.removePrefix(sharedRoot).trimStart('/')
            val category = relative.split('/', limit = 3)
            if (category.firstOrNull() == "Android" && category.getOrNull(1) in setOf("data", "obb", "sandbox")) {
                return null
            }
            if (allFilesEnabled && (!write || relative.isNotEmpty() && relative != "Android")) {
                return "all-files"
            }
        }
        for (raw in safGrants) {
            val dir = safUriToDir(raw) ?: continue
            if (canonical.startsWith("$dir/")) return if (write) "saf-write" else "saf"
        }
        // Public collections: reads need a media permission actually held,
        // writes need All-Files (direct File writes need the manager grant).
        val publicRoot = publicRootFor(canonical) ?: return null
        if (write) {
            return if (allFilesEnabled) "all-files" else null
        }
        return if (mediaReadGranted || allFilesEnabled) "media-scope" else null
    }

    private fun publicRootFor(canonical: String): String? {
        val sdcard = "/storage/emulated/0"
        if (!canonical.startsWith("$sdcard/")) return null
        val rest = canonical.removePrefix("$sdcard/")
        val top = rest.substringBefore('/')
        return when (top) {
            Environment.DIRECTORY_DOWNLOADS, Environment.DIRECTORY_DOCUMENTS,
            Environment.DIRECTORY_PICTURES, Environment.DIRECTORY_MOVIES,
            Environment.DIRECTORY_MUSIC, Environment.DIRECTORY_DCIM,
            Environment.DIRECTORY_AUDIOBOOKS, Environment.DIRECTORY_PODCASTS,
            Environment.DIRECTORY_NOTIFICATIONS, Environment.DIRECTORY_ALARMS,
            Environment.DIRECTORY_RECORDINGS,
            -> "$sdcard/$top"
            else -> null
        }
    }

    fun safUriToDir(raw: String): String? {
        // Mirrors MainActivity.treeUriToPath: externalstorage tree URIs only.
        if (!raw.contains("com.android.externalstorage.documents")) return null
        val id = raw.substringAfter("tree/", "").substringAfter("document/", "")
        if (id.isEmpty()) return null
        val parts = id.split(":", limit = 2)
        val base = when (parts[0]) {
            "primary" -> Environment.getExternalStorageDirectory()
            "home" -> Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS)
            else -> File("/storage/${parts[0]}")
        }
        return if (parts.size < 2 || parts[1].isBlank()) base.absolutePath else File(base, parts[1]).absolutePath
    }

    // ---------------------------------------------------------- all-files

    /** Only true when the user really turned the system switch on. */
    fun refreshAllFiles(): Boolean {
        allFilesEnabled = try {
            Build.VERSION.SDK_INT >= 30 && Environment.isExternalStorageManager()
        } catch (_: Throwable) {
            false
        }
        sharedRoots = if (allFilesEnabled && Build.VERSION.SDK_INT >= 30) {
            val volumes = context.getSystemService(StorageManager::class.java)?.storageVolumes.orEmpty()
            (listOf(Environment.getExternalStorageDirectory()) + volumes.mapNotNull { it.directory })
                .mapNotNull { runCatching { it.canonicalPath }.getOrNull() }.distinct()
        } else {
            listOf(Environment.getExternalStorageDirectory().absolutePath)
        }
        return allFilesEnabled
    }

    fun sharedStorageFolders(): List<File> =
        if (allFilesEnabled) sharedRoots.map(::File) else emptyList()

    @Synchronized
    fun refreshMediaRead(): Boolean {
        val actual = MediaGrants.read(Build.VERSION.SDK_INT) { name ->
            runCatching {
                androidx.core.content.ContextCompat.checkSelfPermission(context, "android.permission.$name") ==
                    android.content.pm.PackageManager.PERMISSION_GRANTED
            }.getOrDefault(false)
        }
        mediaGrants = actual
        // Keep the previous path policy. Never elevate audio, video or selected
        // items into permission to read arbitrary public files.
        mediaReadGranted = actual.images || actual.legacy
        return mediaReadGranted
    }

    // ------------------------------------------------------- trash (safe delete)

    /**
     * Reversible delete: move into <filesDir>/workspaces/.trash/<ts>_<name>
     * first. The caller can restore by moving the entry back.
     */
    fun trash(path: File): File {
        val decision = check(path, write = true)
        if (!decision.allowed) throw SecurityException(decision.reason)
        if (!path.exists()) throw IllegalArgumentException("No such file: $path")
        val trash = trashRoot()
        if (!trash.isDirectory && !trash.mkdirs()) throw IllegalStateException("Cannot create the trash folder.")
        var target = File(trash, "${System.currentTimeMillis()}_${path.name}")
        var suffix = 1
        while (target.exists()) {
            target = File(trash, "${System.currentTimeMillis()}_${suffix}_${path.name}")
            suffix += 1
        }
        if (!path.renameTo(target)) {
            // Cross-device rename: copy then remove the original.
            if (path.isDirectory) {
                path.copyRecursively(target, overwrite = true)
                path.deleteRecursively()
            } else {
                path.inputStream().use { input -> target.outputStream().use { input.copyTo(it) } }
                path.delete()
            }
        }
        return target
    }

    // -------------------------------------------------------------- persist

    @Synchronized
    private fun load() {
        if (!policyFile.isFile) return
        try {
            val json = JSONObject(policyFile.readText())
            safGrants.clear()
            val grants = json.optJSONArray("safGrants") ?: JSONArray()
            for (i in 0 until grants.length()) grants.optString(i)?.takeIf { it.isNotBlank() }?.let(safGrants::add)
            outsideMode = when (json.optString("outsideMode")) {
                Mode.ALLOW_AUTHORIZED.wire -> Mode.ALLOW_AUTHORIZED
                Mode.READ_ONLY.wire -> Mode.READ_ONLY
                else -> Mode.CONFIRM
            }
        } catch (_: Throwable) {
        }
    }

    @Synchronized
    fun save() {
        try {
            val json = JSONObject()
                .put("safGrants", JSONArray(safGrants.toList()))
                .put("outsideMode", outsideMode.wire)
                .put("allFiles", allFilesEnabled)
            policyFile.writeText(json.toString(2))
        } catch (_: Throwable) {
        }
    }

    fun snapshot(): JSONObject = JSONObject().apply {
        put("allFiles", allFilesEnabled)
        put("sharedStorageRoots", JSONArray(sharedStorageFolders().map { it.absolutePath }))
        refreshMediaRead()
        val grants = mediaGrants
        put("mediaRead", mediaReadGranted)
        put("mediaGrants", JSONObject()
            .put("images", grants.images).put("videos", grants.videos)
            .put("audio", grants.audio).put("selectedVisual", grants.selectedVisual)
            .put("legacy", grants.legacy))
        put("outsideMode", outsideMode.wire)
        put("safGrants", JSONArray(safGrants.toList()))
        put("workspacesRoot", workspacesRoot().absolutePath)
        put("trashRoot", trashRoot().absolutePath)
        put("denyList", JSONArray(denyPrefixes + credentialNames))
    }

    fun setOutsideMode(mode: Mode) {
        outsideMode = mode
        save()
    }

    companion object {
        private const val POLICY_NAME = "safety-policy.json"
        const val TRASH_DIR = ".trash"

        @Volatile private var instance: SafetyPolicy? = null

        fun get(context: Context): SafetyPolicy {
            instance?.let { return it }
            synchronized(this) {
                instance?.let { return it }
                val policy = SafetyPolicy(context.applicationContext)
                instance = policy
                return policy
            }
        }
    }
}
