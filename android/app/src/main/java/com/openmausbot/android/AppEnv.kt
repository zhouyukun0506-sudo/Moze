package com.openmausbot.android

import android.content.Context
import android.net.ConnectivityManager
import java.io.File
import java.io.RandomAccessFile
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID

/**
 * Every path and environment variable the on-device server reads.
 *
 * The three executables live in `nativeLibraryDir` (PackageManager extracted
 * them there; `filesDir` is not executable under targetSdk 35). They are
 * exposed to PATH lookups as `filesDir/bin/{node,codex,dsh,opencode}`
 * symlinks, and HOME/bin mirrors them because upstream also scans `$HOME/bin`.
 */
class AppEnv(private val context: Context) {
    val filesDir: File = context.filesDir
    val cacheDir: File = context.cacheDir
    val appDir = File(filesDir, "app")
    val distDir = File(appDir, "dist")
    val serverEntry = File(appDir, "dist-server/index.js")
    val bootstrap = File(appDir, "android-bootstrap.mjs")
    val harnessesDir = File(filesDir, "harnesses")
    val dshEntry = File(harnessesDir, "dsh/entry.mjs")
    val opencodeEntry = File(harnessesDir, "opencode/entry.mjs")
    val cacert = File(filesDir, "cacert.pem")
    val binDir = File(filesDir, "bin")
    val homeDir = File(filesDir, "home")
    val dataDir = File(filesDir, "omb-data")
    val logsDir = File(filesDir, "logs")
    val workspacesDir = File(filesDir, "workspaces")
    val defaultWorkspace = File(workspacesDir, "default")
    val tmpDir = File(cacheDir, "tmp")
    val serverLog = File(logsDir, "server.log")
    val harnessLog = File(logsDir, "harness.log")
    val deviceBridgeFile = File(filesDir, "device-bridge.json")
    val androidMcpServer = File(harnessesDir, "android-mcp/server.mjs")

    val nativeLibDir: String = context.applicationInfo.nativeLibraryDir
    val nodeBinary = File(nativeLibDir, "libnode.so")

    val serverUrl = "http://127.0.0.1:${BackendClient.PORT}"

    fun prepareDirectories() {
        for (dir in listOf(filesDir, cacheDir, homeDir, dataDir, logsDir, workspacesDir, defaultWorkspace, tmpDir, binDir)) {
            if (!dir.isDirectory && !dir.mkdirs()) {
                throw IllegalStateException("Cannot create ${dir.absolutePath}")
            }
        }
        WorkspaceStore(context).ensure()
        // Milestone 13: both skills must be discoverable by every harness on
        // its own (~/.codex, ~/.agents, ~/.config/opencode), not only through
        // the workspace folder.
        SkillSeeder.seedHarnessSkills(homeDir)
        // A workspace backup restored from a computer replaces dataDir and
        // brings that computer's workspaces. Re-seed them so imported bots
        // still learn the phone's device tools and Intelligence UI widget
        // contract (otherwise their widgets stop being emitted after import).
        SkillSeeder.seedDataDirWorkspaces(dataDir)
        seedDeviceMcpConfig()
    }

    /**
     * Seeds the Android device MCP server into config.json once, so every bot
     * discovers the phone's own tools through OpenMausBot's normal MCP registry.
     * An entry the person already edited is left exactly as it is.
     */
    fun seedDeviceMcpConfig() {
        try {
            if (!androidMcpServer.isFile) return
            val configFile = File(dataDir, "config.json")
            val config = if (configFile.isFile) {
                val parsed = try {
                    org.json.JSONObject(configFile.readText())
                } catch (_: Throwable) {
                    null
                }
                if (parsed != null) {
                    parsed
                } else {
                    // Never overwrite a config we could not parse: keep the person's
                    // file beside it as config.json.bad-<timestamp> and seed fresh.
                    if (preserveMalformedConfig(configFile) == null) return
                    org.json.JSONObject()
                }
            } else {
                org.json.JSONObject()
            }
            val servers = config.optJSONObject("mcpServers") ?: org.json.JSONObject()
            val existing = servers.optJSONObject(MCP_SERVER_NAME)
            val reservedEnv = existing?.optJSONObject("env")?.keys()?.asSequence()?.any { it.startsWith("OMB_") } == true
            if (existing == null || reservedEnv) {
                servers.put(
                    MCP_SERVER_NAME,
                    org.json.JSONObject().apply {
                        put("command", "node")
                        put("args", org.json.JSONArray().put(androidMcpServer.absolutePath))
                        put("enabled", true)
                    },
                )
                config.put("mcpServers", servers)
                val temp = File(dataDir, ".config.json.${UUID.randomUUID()}.tmp")
                try {
                    temp.writeText(config.toString(2))
                    try {
                        Files.move(
                            temp.toPath(),
                            configFile.toPath(),
                            StandardCopyOption.ATOMIC_MOVE,
                            StandardCopyOption.REPLACE_EXISTING,
                        )
                    } catch (_: AtomicMoveNotSupportedException) {
                        Files.move(temp.toPath(), configFile.toPath(), StandardCopyOption.REPLACE_EXISTING)
                    }
                } finally {
                    try {
                        if (temp.exists()) temp.delete()
                    } catch (_: Throwable) {
                    }
                }
            }
        } catch (_: Throwable) {
            // A malformed or read-only config still leaves the app usable.
        }
    }

    /** Moves an unparseable config.json aside without ever deleting or truncating it. */
    private fun preserveMalformedConfig(configFile: File): File? {
        return try {
            val parent = configFile.parentFile ?: return null
            val stamp = System.currentTimeMillis()
            var backup = File(parent, "${configFile.name}.bad-$stamp")
            var suffix = 1
            while (backup.exists() && suffix < 100) {
                backup = File(parent, "${configFile.name}.bad-$stamp-$suffix")
                suffix += 1
            }
            if (backup.exists()) return null
            try {
                Files.move(configFile.toPath(), backup.toPath(), StandardCopyOption.ATOMIC_MOVE)
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(configFile.toPath(), backup.toPath())
            }
            backup
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Creates the PATH names for the four native executables. Returns readable
     * problems; a device that refuses symlinks is reported rather than hidden,
     * because without them the drivers cannot find `codex`/`dsh`/`opencode`.
     */
    fun ensureBinaryLinks(): List<String> {
        val problems = mutableListOf<String>()
        val homeBin = File(homeDir, "bin")
        if (!homeBin.isDirectory && !homeBin.mkdirs()) {
            problems += "cannot create ${homeBin.absolutePath}"
        }
        val links = listOf(
            "node" to File(nativeLibDir, "libnode.so"),
            "npm" to File(nativeLibDir, "libmozeexec.so"),
            "npx" to File(nativeLibDir, "libmozeexec.so"),
        ) + if (BuildConfig.TERMINAL_ONLY_OPTIONAL_CLI) emptyList() else listOf(
            "codex" to File(nativeLibDir, "libcodex.so"),
            "dsh" to File(nativeLibDir, "libdsh_cli.so"),
            "opencode" to File(nativeLibDir, "libopencode_cli.so"),
        )
        for ((name, target) in links) {
            if (!target.isFile) {
                problems += "$name: missing ${target.absolutePath}"
                continue
            }
            for (dir in listOf(binDir, homeBin)) {
                if (dir == homeBin && (name == "npm" || name == "npx")) continue
                linkOrReplace(File(dir, name), target)?.let { problems += "$name in ${dir.name}: $it" }
            }
        }
        // PackageManager assigns a different nativeLibraryDir on every upgrade.
        val npmPrefix = File(homeDir, ".moze-npm")
        val wrappers = File(npmPrefix, "commands")
        wrappers.mkdirs()
        val launcher = File(nativeLibDir, "libmozeexec.so")
        val bins = File(npmPrefix, "bin")
        bins.listFiles().orEmpty().filter { it.isFile && !it.name.startsWith(".") && it.name !in setOf("npm","npx","node","sh") }.forEach { entry ->
            val link = File(wrappers, entry.name)
            if (!link.exists() || Files.isSymbolicLink(link.toPath())) {
                linkOrReplace(link, launcher)?.let { problems += "npm ${entry.name}: $it" }
            }
        }
        return problems
    }

    private fun linkOrReplace(link: File, target: File): String? {
        return try {
            if (Files.isSymbolicLink(link.toPath()) || link.exists()) {
                Files.deleteIfExists(link.toPath())
            }
            Files.createSymbolicLink(link.toPath(), target.toPath())
            if (!Files.isExecutable(link.toPath())) {
                "created but not executable -> ${target.absolutePath}"
            } else {
                null
            }
        } catch (t: Throwable) {
            "${t.javaClass.simpleName}: ${t.message}"
        }
    }

    /** Active DNS servers, because Android has no `/etc/resolv.conf` for c-ares to read. */
    fun dnsServers(): List<String> {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return emptyList()
        val network = manager.activeNetwork ?: return emptyList()
        val properties = manager.getLinkProperties(network) ?: return emptyList()
        return properties.dnsServers.mapNotNull { address -> address.hostAddress?.substringBefore('%')?.takeIf { it.isNotBlank() } }
    }

    /** The child env. Inherited Android variables (ANDROID_ROOT, TZ, ...) stay; every OMB_* value is ours. */
    fun environment(forTerminal: Boolean = false): Map<String, String> {
        val npmPrefix = File(homeDir, ".moze-npm")
        val launchers = File(npmPrefix, "commands")
        val protectedBackend = BuildConfig.TERMINAL_ONLY_OPTIONAL_CLI && !forTerminal
        val path = mutableListOf(binDir.absolutePath)
        if (!protectedBackend) {
            path += launchers.absolutePath
            System.getenv("PATH")?.split(':')?.filter { it.isNotBlank() }?.forEach { if (it !in path) path += it }
        }
        listOf("/system/bin", "/system/xbin", "/vendor/bin").forEach { if (it !in path) path += it }

        val dns = dnsServers()
        val env = LinkedHashMap<String, String>()
        env["PATH"] = path.joinToString(":")
        env["OMB_EXTRA_PATH"] = if (protectedBackend) binDir.absolutePath else binDir.absolutePath + ":" + launchers.absolutePath
        env["npm_config_prefix"] = npmPrefix.absolutePath
        env["npm_config_cache"] = File(cacheDir, "npm").absolutePath
        env["npm_config_script_shell"] = File(nativeLibDir, "libmozeexec.so").absolutePath
        env["npm_config_update_notifier"] = "false"
        env["npm_config_fund"] = "false"
        env["npm_config_audit"] = "false"
        env["SHELL"] = "/system/bin/sh"
        env["HOME"] = homeDir.absolutePath
        env["TMPDIR"] = tmpDir.absolutePath
        env["TMP"] = tmpDir.absolutePath
        env["TEMP"] = tmpDir.absolutePath
        env["OMB_APP_DIR"] = filesDir.absolutePath
        env["OMB_NATIVE_LIB_DIR"] = nativeLibDir
        env["LD_LIBRARY_PATH"] = nativeLibDir
        if (!protectedBackend) {
            env["OMB_DSH_ENTRY"] = dshEntry.absolutePath
            env["OMB_OPENCODE_ENTRY"] = opencodeEntry.absolutePath
        }
        env["OMB_DATA_DIR"] = dataDir.absolutePath
        env["OMB_STATIC_DIR"] = distDir.absolutePath
        env["OMB_PORT"] = BackendClient.PORT.toString()
        env["OMB_HOST"] = "127.0.0.1"
        env["OMB_LOOPBACK_TRUST"] = "service"
        env["OMB_APP_VERSION"] = BuildConfig.VERSION_NAME
        env["OMB_ANDROID"] = "1"
        env["OMB_ANDROID_APP"] = "1"
        env["OMB_ANDROID_BRIDGE_FILE"] = deviceBridgeFile.absolutePath
        env["OMB_ANDROID_MCP_SERVER"] = androidMcpServer.absolutePath
        env["OMB_CACERT_FILE"] = cacert.absolutePath
        // Node and OpenSSL read these at process start; Rust's codex (rustls /
        // native-tls) honours SSL_CERT_FILE where it uses OpenSSL.
        env["SSL_CERT_FILE"] = cacert.absolutePath
        env["NODE_EXTRA_CA_CERTS"] = cacert.absolutePath
        // Loaded by every Node process the server starts (itself, dsh, opencode,
        // MCP servers). It is side-effect-only, so inheriting it is safe.
        env["NODE_OPTIONS"] = "--import file://${bootstrap.absolutePath}"
        // Node >= 22 persists compiled V8 bytecode here; warm boots and CLI
        // harness invocations skip re-parsing the same JS bundles (verified on
        // libnode.so v24.22.3).
        env["NODE_COMPILE_CACHE"] = File(cacheDir, "v8-compile-cache").apply { mkdirs() }.absolutePath
        if (dns.isNotEmpty()) env["OMB_ANDROID_DNS_SERVERS"] = dns.joinToString(",")
        return env
    }

    fun tail(file: File, lines: Int): List<String> {
        if (!file.isFile || lines <= 0) return emptyList()
        val wanted = lines.coerceAtMost(MAX_TAIL_LINES)
        return try {
            RandomAccessFile(file, "r").use { raf ->
                val length = raf.length()
                if (length <= 0L) return@use emptyList()
                val start = maxOf(0L, length - MAX_TAIL_BYTES)
                val bytes = ByteArray((length - start).toInt())
                raf.seek(start)
                raf.readFully(bytes)
                var text = String(bytes, Charsets.UTF_8)
                if (start > 0L) {
                    // Drop the partial first line cut by the bounded window.
                    val newline = text.indexOf('\n')
                    if (newline >= 0) text = text.substring(newline + 1)
                }
                val split = text.split('\n')
                val cleaned = if (split.isNotEmpty() && split.last().isEmpty()) split.dropLast(1) else split
                cleaned.map { it.trimEnd('\r') }.takeLast(wanted)
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    companion object {
        const val MCP_SERVER_NAME = "android-device"
        private const val MAX_TAIL_BYTES = 128L * 1024L
        private const val MAX_TAIL_LINES = 2000
    }
}
