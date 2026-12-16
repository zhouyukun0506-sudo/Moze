package com.openmausbot.android.feature.cli

import java.io.File
import java.nio.file.Files

/**
 * Build-machine tests for [CliCore] — the Android-free half of Terminal & CLI.
 *
 * Run with `bash scripts/test-cli-core.sh` from the `android/` module. Local
 * fixtures are created in a temporary directory only.
 */
object CliCoreTest {

    private var passed = 0
    private var failed = 0
    private lateinit var fixture: File

    private fun check(name: String, block: () -> Unit) {
        try {
            block()
            passed += 1
            println("ok   $name")
        } catch (t: Throwable) {
            failed += 1
            println("FAIL $name -> ${t.message}")
        }
    }

    private fun expect(condition: Boolean, message: String) {
        if (!condition) throw AssertionError(message)
    }

    private fun expectEquals(expected: Any?, actual: Any?, what: String) {
        if (expected != actual) throw AssertionError("$what: expected <$expected> but was <$actual>")
    }

    @JvmStatic
    fun main(args: Array<String>) {
        fixture = Files.createTempDirectory("moze-cli-core").toFile()
        try {
            tokenizerTests()
            nameTests()
            digestTests()
            pathTests()
            versionTests()
            outputTests()
        } finally {
            fixture.deleteRecursively()
        }
        println()
        println("$passed passed, $failed failed")
        if (failed > 0) kotlin.system.exitProcess(1)
    }

    // ---------------------------------------------------------- tokenizing

    private fun tokenizerTests() {
        check("tokenizes plain words") {
            expectEquals(listOf("codex", "--version"), CliCore.tokenize("  codex   --version "), "tokens")
        }
        check("keeps quoted spaces in one argument") {
            expectEquals(listOf("echo", "hello world"), CliCore.tokenize("echo \"hello world\""), "double quotes")
            expectEquals(listOf("echo", "hello world"), CliCore.tokenize("echo 'hello world'"), "single quotes")
        }
        check("keeps shell metacharacters literal") {
            expectEquals(listOf("echo", "a|b", "*.js", ">", "out.log"),
                CliCore.tokenize("echo 'a|b' *.js > out.log"), "metacharacters")
        }
        check("honours backslash escapes") {
            expectEquals(listOf("echo", "a b"), CliCore.tokenize("echo a\\ b"), "escape")
            expectEquals(listOf("echo", "say \"hi\""), CliCore.tokenize("echo \"say \\\"hi\\\"\""), "escaped quote")
        }
        check("keeps an explicit empty argument") {
            expectEquals(listOf("echo", ""), CliCore.tokenize("echo \"\""), "empty argument")
        }
        check("refuses unterminated quotes") {
            val error = runCatching { CliCore.tokenize("echo \"oops") }.exceptionOrNull()
            expect(error is CliCore.CommandLineException, "expected a CommandLineException")
        }
        check("refuses a dangling backslash") {
            val error = runCatching { CliCore.tokenize("echo \\") }.exceptionOrNull()
            expect(error is CliCore.CommandLineException, "expected a CommandLineException")
        }
        check("refuses NUL bytes") {
            expect(runCatching { CliCore.tokenize("echo \u0000") }.isFailure, "NUL must be refused")
        }
        check("empty input yields no tokens") {
            expectEquals(emptyList<String>(), CliCore.tokenize("   "), "empty")
        }
    }

    // --------------------------------------------------------------- names

    private fun nameTests() {
        check("accepts a lowercase command name") {
            expectEquals(null, CliCore.validateToolName("my-tool_2.js"), "valid name")
        }
        check("rejects uppercase, digits and path traversal") {
            expect(CliCore.validateToolName("MyTool") != null, "uppercase")
            expect(CliCore.validateToolName("2tool") != null, "leading digit")
            expect(CliCore.validateToolName("../tool") != null, "traversal")
            expect(CliCore.validateToolName("a/b") != null, "slash")
            expect(CliCore.validateToolName("") != null, "empty")
            expect(CliCore.validateToolName("x".repeat(40)) != null, "too long")
        }
        check("refuses to shadow the bundled CLIs") {
            for (name in listOf("node", "codex", "dsh", "opencode", "sh", "adb")) {
                expect(CliCore.validateToolName(name) != null, "$name must be reserved")
            }
        }
        check("suggests clean names from picked file names") {
            expectEquals("my-tool", CliCore.suggestedName("My Tool.js"), "spaces")
            expectEquals("report-generator", CliCore.suggestedName("Report Generator.mjs"), "mjs")
            expectEquals("cli-2024", CliCore.suggestedName("2024.cjs"), "leading digit")
            expectEquals("my-cli", CliCore.suggestedName(".js"), "empty stem")
        }
        check("only accepts JavaScript extensions") {
            expect(CliCore.isJavaScript("tool.js"), "js")
            expect(CliCore.isJavaScript("tool.mjs"), "mjs")
            expect(CliCore.isJavaScript("tool.cjs"), "cjs")
            expect(!CliCore.isJavaScript("tool.elf"), "elf")
            expect(!CliCore.isJavaScript("tool"), "no extension")
        }
    }

    // -------------------------------------------------------------- digests

    private fun digestTests() {
        check("hashes the known sha256 vector") {
            expectEquals(
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                CliCore.sha256("abc".toByteArray()),
                "sha256(abc)",
            )
        }
        check("hashes a fixture file byte-for-byte") {
            val file = File(fixture, "cli.js")
            file.writeText("console.log('hello')\n")
            expectEquals(CliCore.sha256(file.readBytes()), CliCore.sha256(file), "file digest")
            expectEquals(64, CliCore.sha256(file).length, "digest length")
        }
        check("shortens digests for display") {
            expectEquals("ba7816bf8f01cfea", CliCore.shortDigest(CliCore.sha256("abc".toByteArray())), "short digest")
        }
    }

    // ---------------------------------------------------------------- paths

    private fun pathTests() {
        check("npm inventory accepts the system data root alias, not redirects under it") {
            val parent = fixture.canonicalFile
            val real = File(parent, "data-package").also { it.mkdirs() }
            val alias = Files.createSymbolicLink(File(parent, "user-package").toPath(), real.toPath()).toFile()
            val files = File(alias, "files").also { it.mkdirs() }
            val path = File(files, "home/.moze-npm/lib/node_modules").also { it.mkdirs() }
            val normalized = CliCore.globalNpmInventoryRoot(files)
            expectEquals(path.canonicalFile, normalized, "authorized alias")
            expect(normalized!!.isDirectory, "global root")
            val inside = File(files, "other").also { it.mkdirs() }
            val outside = File(parent, "not-authorized").also { it.mkdirs() }
            expect(path.delete(), "fixture must be empty")
            for (target in listOf(inside, outside)) {
                Files.createSymbolicLink(path.toPath(), target.toPath())
                expectEquals(null, CliCore.globalNpmInventoryRoot(files), "package redirect")
                Files.delete(path.toPath())
            }
        }

        val root = File(fixture, "sandbox").apply { mkdirs() }
        val inside = File(root, "workspaces/default").apply { mkdirs() }
        val sibling = File(fixture, "sandbox-other").apply { mkdirs() }
        check("accepts the root and its descendants") {
            expect(CliCore.isWithin(root, root), "root")
            expect(CliCore.isWithin(root, inside), "descendant")
        }
        check("rejects siblings and traversal escapes") {
            expect(!CliCore.isWithin(root, sibling), "sibling")
            expect(!CliCore.isWithin(root, File(root, "../sandbox-other")), "..")
            expect(!CliCore.isWithin(root, File("/system/bin/sh")), "absolute escape")
        }
        check("rejects a symlink that points outside the sandbox") {
            val link = File(root, "escape")
            val created = runCatching { Files.createSymbolicLink(link.toPath(), sibling.toPath()) }.isSuccess
            if (created) expect(!CliCore.isWithin(root, link), "symlink escape")
        }
    }

    // ------------------------------------------------------------- versions

    private fun versionTests() {
        check("compares APK version codes") {
            expect(CliCore.isNewer(212, 211), "newer")
            expect(!CliCore.isNewer(211, 211), "same")
            expect(!CliCore.isNewer(210, 211), "older")
        }
        check("requires the exact same signer set") {
            expect(CliCore.sameSigner(listOf("AA", "bb"), listOf("aa", "BB")), "case-insensitive match")
            expect(!CliCore.sameSigner(listOf("aa"), listOf("aa", "bb")), "extra signer")
            expect(!CliCore.sameSigner(listOf("aa"), emptyList()), "missing signer")
        }
        check("clamps timeouts") {
            expectEquals(CliCore.DEFAULT_TIMEOUT_MS, CliCore.clampTimeout(null), "default")
            expectEquals(CliCore.MIN_TIMEOUT_MS, CliCore.clampTimeout(10), "min")
            expectEquals(CliCore.MAX_TIMEOUT_MS, CliCore.clampTimeout(900_000), "max")
            expectEquals(45_000, CliCore.clampTimeout(45_000), "passthrough")
        }
        check("cleans a version line") {
            expectEquals("codex-cli 0.2.1", CliCore.cleanVersion("\u001b[0m\ncodex-cli 0.2.1\n"), "first line")
            expectEquals("v24.22.3", CliCore.cleanVersion("v24.22.3"), "single line")
            expectEquals("", CliCore.cleanVersion("   \n  "), "blank")
        }
    }

    // -------------------------------------------------------------- output

    private fun outputTests() {
        check("caps captured output and flags truncation") {
            val capture = CliCore.BoundedCapture(8)
            capture.append("0123456789".toByteArray())
            expectEquals("01234567", capture.text(), "prefix")
            expect(capture.truncated, "truncated")
        }
        check("does not split a multi-byte character at the cap") {
            val chinese = "中".toByteArray(Charsets.UTF_8)
            expectEquals(3, chinese.size, "utf8 length")
            val capture = CliCore.BoundedCapture(4)
            capture.append(byteArrayOf(chinese[0], chinese[1], chinese[2], chinese[0], chinese[1]))
            expectEquals("中", capture.text(), "whole code point only")
            expect(capture.truncated, "truncated")
        }
        check("keeps ascii intact when trimming partial utf8") {
            val bytes = "ok".toByteArray() + byteArrayOf(0xE4.toByte())
            expectEquals("ok", String(CliCore.trimIncompleteUtf8(bytes), Charsets.UTF_8), "ascii prefix")
        }
        check("empty capture is empty") {
            expectEquals("", CliCore.BoundedCapture(4).text(), "empty")
        }
    }
}
