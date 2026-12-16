package com.openmausbot.android.feature.cli

import java.io.File
import java.io.IOException
import java.security.MessageDigest

/**
 * The Android-free half of the Terminal & CLI feature.
 *
 * Everything here is deliberately free of `android.*` imports so it can be
 * compiled and exercised on the build machine with plain Kotlin (see
 * `scripts/tests/CliCoreTest.kt`): quoting/argument splitting, command-name
 * validation, path containment, digests, APK version/signer comparison and the
 * bounded output buffer. The Android half ([CliTerminalEngine],
 * [CliToolStore], [MozeCliTerminalChannel]) only wires these rules to the app
 * sandbox and the Flutter channel.
 */
object CliCore {
    /**
     * Android can alias the OS-owned package directory (/data/user/0/... to
     * /data/data/...). Resolve that prefix only, not the mutable npm tree.
     * A redirected files, home, prefix or node_modules directory stays invalid,
     * even if the link target is another directory inside the same sandbox.
     */
    fun globalNpmInventoryRoot(filesDir: File): File? {
        val app = filesDir.absoluteFile.parentFile?.canonicalFile ?: return null
        val base = File(app, filesDir.name)
        val root = File(base, "home/.moze-npm/lib/node_modules")
        return root.takeIf { it.canonicalFile == it.absoluteFile && isWithin(base, it) }
    }


    /** Per-stream cap for a live command result (stdout and stderr each). */
    const val MAX_OUTPUT_BYTES = 128 * 1024

    /** Logs keep less than the live result so the in-memory history stays small. */
    const val MAX_HISTORY_OUTPUT_BYTES = 16 * 1024

    /** At most this many finished commands are kept; nothing is written to disk. */
    const val MAX_HISTORY = 30

    const val MIN_TIMEOUT_MS = 1_000

    const val MAX_TIMEOUT_MS = 180_000

    const val DEFAULT_TIMEOUT_MS = 30_000

    /** Command names the bundled native CLIs already own; an installed script may not shadow them. */
    val RESERVED_TOOL_NAMES = setOf(
        "node", "nodejs", "codex", "dsh", "opencode",
        "sh", "ash", "bash", "dash", "su", "sudo", "adb", "busybox", "toybox",
        "pm", "am", "cmd", "settings", "env", "exec", "nohup",
    )

    private val TOOL_NAME = Regex("^[a-z][a-z0-9._-]{0,31}$")

    /** A command line the shell-free tokenizer refuses. */
    class CommandLineException(message: String) : IllegalArgumentException(message)

    /**
     * Splits a command line into argv without involving `/system/bin/sh`.
     *
     * Quotes and backslash escapes behave the way a person expects; pipes,
     * globs and redirection stay literal arguments unless the person explicitly
     * runs `sh -c '...'`. No variable or command substitution happens, so a
     * pasted line can never expand into something the person did not type.
     */
    fun tokenize(input: String): List<String> {
        if (input.indexOf('\u0000') >= 0) throw CommandLineException("The command contains a NUL byte.")
        val tokens = ArrayList<String>()
        val current = StringBuilder()
        var hasToken = false
        var quote: Char? = null
        var index = 0
        while (index < input.length) {
            val ch = input[index]
            if (quote == '\'') {
                if (ch == '\'') quote = null else current.append(ch)
                index++
                continue
            }
            if (quote == '"') {
                if (ch == '\\' && index + 1 < input.length && (input[index + 1] == '"' || input[index + 1] == '\\')) {
                    current.append(input[index + 1])
                    index += 2
                    continue
                }
                if (ch == '"') quote = null else current.append(ch)
                index++
                continue
            }
            when {
                ch == '\\' -> {
                    if (index + 1 >= input.length) throw CommandLineException("The command ends with a dangling backslash.")
                    current.append(input[index + 1])
                    hasToken = true
                    index += 2
                }
                ch == '\'' || ch == '"' -> {
                    quote = ch
                    hasToken = true
                    index++
                }
                ch.isWhitespace() -> {
                    if (hasToken) {
                        tokens.add(current.toString())
                        current.setLength(0)
                        hasToken = false
                    }
                    index++
                }
                else -> {
                    current.append(ch)
                    hasToken = true
                    index++
                }
            }
        }
        if (quote != null) throw CommandLineException("The command has an unterminated quote.")
        if (hasToken) tokens.add(current.toString())
        return tokens
    }

    /** Returns null when [name] is a usable installed-command name, or the reason it is not. */
    fun validateToolName(name: String): String? {
        val clean = name.trim()
        if (clean.isEmpty()) return "Enter a command name."
        if (!TOOL_NAME.matches(clean)) {
            return "Use 1-32 lowercase letters, digits, dots, dashes or underscores, starting with a letter."
        }
        if (clean in RESERVED_TOOL_NAMES) return "\"$clean\" belongs to a bundled CLI. Choose another name."
        return null
    }

    /** A conservative, readable command name suggested from the picked file name. */
    fun suggestedName(fileName: String): String {
        val stem = fileName.trim().substringBeforeLast('.', fileName.trim())
        val cleaned = stem.lowercase().map { ch ->
            if (ch in 'a'..'z' || ch in '0'..'9' || ch == '.' || ch == '-' || ch == '_') ch else '-'
        }.joinToString("").trim('-', '.', '_').take(24)
        val safe = when {
            cleaned.isEmpty() -> "my-cli"
            !cleaned.first().isLetter() -> "cli-$cleaned"
            else -> cleaned
        }.take(32).trimEnd('-', '.', '_')
        return if (safe.isEmpty()) "my-cli" else safe
    }

    /** True when [name] looks like a JavaScript file this feature can install. */
    fun isJavaScript(fileName: String): Boolean {
        val lower = fileName.trim().lowercase()
        return lower.endsWith(".js") || lower.endsWith(".mjs") || lower.endsWith(".cjs")
    }

    fun sha256(bytes: ByteArray): String = hex(MessageDigest.getInstance("SHA-256").digest(bytes))

    fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return hex(digest.digest())
    }

    fun hex(bytes: ByteArray): String {
        val out = StringBuilder(bytes.size * 2)
        for (byte in bytes) {
            val value = byte.toInt() and 0xFF
            out.append(HEX[value ushr 4]).append(HEX[value and 0x0F])
        }
        return out.toString()
    }

    /** Short, copy-friendly fingerprint used in confirmations and lists. */
    fun shortDigest(digest: String): String = digest.take(16)

    /**
     * Canonical containment check: [target] must be [root] or below it. A
     * symlink is resolved first, so `..` or a link cannot leave the sandbox.
     */
    fun isWithin(root: File, target: File): Boolean {
        return try {
            val canonicalRoot = root.canonicalFile
            val canonicalTarget = target.canonicalFile
            canonicalTarget.path == canonicalRoot.path ||
                canonicalTarget.path.startsWith(canonicalRoot.path + File.separator)
        } catch (_: IOException) {
            false
        }
    }

    fun clampTimeout(requested: Int?): Int =
        (requested ?: DEFAULT_TIMEOUT_MS).coerceIn(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS)

    fun isNewer(candidateVersionCode: Long, installedVersionCode: Long): Boolean =
        candidateVersionCode > installedVersionCode

    /** Signer sets must match exactly: a re-signed APK is never treated as an update. */
    fun sameSigner(left: List<String>, right: List<String>): Boolean {
        if (left.isEmpty() || right.isEmpty()) return false
        val a = left.map { it.trim().lowercase() }.toSet()
        val b = right.map { it.trim().lowercase() }.toSet()
        return a == b
    }

    /** First line of a `--version` answer, stripped of ANSI/control characters and capped. */
    fun cleanVersion(raw: String): String {
        val line = ANSI.replace(raw, "").lineSequence().map { it.trim() }
            .firstOrNull { it.isNotEmpty() } ?: return ""
        return line.filter { !it.isISOControl() }.take(120).trim()
    }

    /** Bounded, thread-safe byte capture used for stdout/stderr, never unbounded memory. */
    class BoundedCapture(limitBytes: Int = MAX_OUTPUT_BYTES) {
        private val limit = limitBytes.coerceAtLeast(1)
        private val buffer = java.io.ByteArrayOutputStream(minOf(limit, 8 * 1024))
        private var stored = 0

        @Volatile
        var truncated: Boolean = false
            private set

        @Synchronized
        fun append(source: ByteArray, offset: Int = 0, length: Int = source.size) {
            if (length <= 0) return
            val room = limit - stored
            if (room <= 0) {
                truncated = true
                return
            }
            val take = minOf(room, length)
            buffer.write(source, offset, take)
            stored += take
            if (take < length) truncated = true
        }

        @Synchronized
        fun text(): String {
            if (stored == 0) return ""
            val bytes = trimIncompleteUtf8(buffer.toByteArray())
            return String(bytes, Charsets.UTF_8)
        }

        @Synchronized
        fun byteCount(): Int = stored
    }

    /** Drops a trailing partial UTF-8 sequence so a cap never renders a replacement glyph. */
    fun trimIncompleteUtf8(bytes: ByteArray): ByteArray {
        if (bytes.isEmpty()) return bytes
        var index = bytes.size - 1
        var continuation = 0
        while (index >= 0 && (bytes[index].toInt() and 0xC0) == 0x80 && continuation < 3) {
            index -= 1
            continuation += 1
        }
        if (index < 0) return ByteArray(0)
        val lead = bytes[index].toInt() and 0xFF
        val expected = when {
            lead and 0x80 == 0 -> 1
            lead and 0xE0 == 0xC0 -> 2
            lead and 0xF0 == 0xE0 -> 3
            lead and 0xF8 == 0xF0 -> 4
            else -> 1
        }
        val end = index + expected
        return if (end > bytes.size) bytes.copyOf(index) else bytes
    }

    private val HEX = "0123456789abcdef".toCharArray()
    private val ANSI = Regex("\u001B\\[[0-9;?]*[ -/]*[@-~]")
}
