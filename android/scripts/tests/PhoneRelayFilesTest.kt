package com.openmausbot.android.feature.flutter

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.attribute.BasicFileAttributes
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.Executors

// Host JVM, synthetic data. The Android descriptor adapter and OS clipboard
// permissions are intentionally not simulated by these filesystem tests.
fun main() {
    val temp = Files.createTempDirectory("phone-file-test").toFile().canonicalFile
    try {
        val root = File(temp, "phone").apply { check(mkdir()) }
        val cache = File(temp, "cache").apply { check(mkdir()) }
        val nested = File(root, "相册").apply { check(mkdir()) }
        val extra = File(nested, "sub").apply { check(mkdir()) }
        File(extra, "tooDeep").mkdir()
        val untouched = File(temp, "outside").apply { writeText("private") }
        val max = ByteArray(262144) { (it * 13).toByte() }
        fun ByteArray.sha() = MessageDigest.getInstance("SHA-256").digest(this)
        fun ByteArray.encoded() = Base64.getEncoder().encodeToString(this)
        val source = File(root, "图📁.bin").apply { writeBytes(max) }
        File(root, "large").writeBytes(max + 0.toByte())
        File(root, ".hidden").writeText("private")
        File(root, "not\u202e.txt").writeText("spoofed")
        Files.createSymbolicLink(File(root, "soft").toPath(), untouched.toPath())
        Files.createSymbolicLink(File(root, "link-dir").toPath(), temp.toPath())
        Files.createLink(File(root, "hard").toPath(), untouched.toPath())
        var nanos = 1L
        val vault = PhoneRelayFileGrants(
            singleLink = { (Files.getAttribute(it.toPath(), "unix:nlink", NOFOLLOW_LINKS) as Number).toLong() == 1L },
            pin = { file, key, directory ->
                val attrs = Files.readAttributes(file.toPath(), BasicFileAttributes::class.java, NOFOLLOW_LINKS)
                check(attrs.fileKey() == key && attrs.isDirectory == directory)
                PhoneRelayFileGrants.Pinned(file) {}
            },
            now = { nanos },
        )
        fun call(kind: String, body: Map<String, Any?> = emptyMap(), peer: String = "mac1", epoch: Long = 7,
                 workspace: File = root, gate: () -> Unit = {}) =
            vault.execute(peer, epoch, workspace, cache, kind, body, gate)
        fun list(id: String? = null) =
            (call("file.list", if (id != null) mapOf("folderId" to id) else emptyMap())["items"] as List<*>)
                .map { it as Map<*, *> }
        fun handle(name: String, folder: String? = null) =
            list(folder).single { it["name"] == name }["id"] as String
        fun read(id: String) = Base64.getDecoder().decode(call("file.read", mapOf("fileId" to id))["data"] as String)
        fun payload(name: String, bytes: ByteArray = max) = mapOf("name" to name, "data" to bytes.encoded())
        fun reject(why: String, action: () -> Unit) {
            check(runCatching(action).isFailure) { "accepted: $why" }
            check(untouched.readText() == "private")
            check(cache.listFiles()!!.isEmpty())
        }
        val items = list()
        check(items.map { it["name"] } == listOf(nested.name, source.name))
        check(items.none { it.toString().contains(temp.path) || "path" in it })
        val folder = handle(nested.name)
        val leaf = handle(source.name)
        val sub = handle(extra.name, folder)
        check(list(sub).isEmpty())
        check(vault.label("mac1", 7, "file.read", mapOf("fileId" to leaf)) == source.name)
        check(vault.label("mac2", 7, "file.read", mapOf("fileId" to leaf)) == null)
        check(read(leaf).sha().contentEquals(max.sha()))
        val body = mapOf("fileId" to leaf)
        reject("peer") { call("file.read", body, "mac2") }
        reject("generation") { call("file.read", body, epoch = 8) }
        reject("root switch") { call("file.read", body, workspace = nested) }
        reject("directory as file") { read(folder) }
        reject("file as directory") { list(leaf) }
        reject("raw file path") { read(source.path) }
        reject("raw folder path") { list(nested.path) }
        reject("root fallback") { call("file.list", mapOf("folderId" to null)) }
        reject("extra key") { call("file.read", body + ("path" to source.path)) }
        reject("missing approval") { call("file.read", body) { error("revoked") } }
        println("PASS JVM: scoped 256 KiB SHA-256, hidden/linked/oversize filtering, depth, peer, scope, opaque IDs")
        val checkName = "同名-📦.png"
        val pool = Executors.newFixedThreadPool(4)
        try {
            val blocks = (1..24).map { i -> ByteArray(1024) { (i + it).toByte() } }
            val jobs = blocks.map { bytes ->
                pool.submit<String> {
                    val saved = call("file.write", payload(checkName, bytes) + ("folderId" to sub))
                    check(saved["saved"] == true)
                    saved["name"] as String
                }
            }
            val names = jobs.map { it.get() }
            check(names.toSet().size == blocks.size)
            names.zip(blocks).forEach { (name, block) ->
                check(File(extra, name).readBytes().sha().contentEquals(block.sha()))
            }
            check(list(sub).size == blocks.size)
            check(cache.listFiles()!!.isEmpty())
        } finally { pool.shutdownNow() }
        for (bad in listOf("..", ".private", "/root", "../x", "x\\y", " x", "x\n", "x\u202e", "x\u0000", "x".repeat(181))) {
            reject("unsafe name") { call("file.write", payload(bad, byteArrayOf())) }
        }
        for (bad in listOf("AB==", "AA", "AA=A", " !@@", (max + 1.toByte()).encoded())) {
            reject("bad bytes") { call("file.write", mapOf("name" to "no", "data" to bad)) }
        }
        reject("nested explicit path") { call("file.write", payload("no") + ("folderId" to nested.path)) }
        reject("revoke at commit") {
            call("file.write", payload("no")) { check(!File(root, "no").exists()) }
        }
        check(!File(root, "no").exists())
        check(call("file.write", payload(source.name)) == mapOf("saved" to true, "name" to "图📁 (2).bin"))
        check(read(leaf).contentEquals(max))
        val maxName = "n".repeat(176) + ".png"
        val original = File(root, maxName).apply { writeText("original") }
        val renamed = call("file.write", payload(maxName))["name"] as String
        check(renamed.length <= 180 && renamed.endsWith(" (2).png"))
        check(File(root, renamed).readBytes().contentEquals(max) && original.readText() == "original")
        val empty = call("file.write", payload("empty", byteArrayOf()))
        check(read(handle(empty["name"] as String)).isEmpty())
        println("PASS JVM: 24 simultaneous same-name imports hashed individually; no-clobber, bad Base64, atomic rollback, empty file")
        check(source.renameTo(File(root, "old")))
        source.writeBytes(max.reversedArray())
        reject("replaced inode") { read(leaf) }
        val folder2 = handle(nested.name)
        check(nested.renameTo(File(root, "moved")))
        Files.createSymbolicLink(nested.toPath(), temp.toPath())
        reject("symlink swap") { call("file.write", payload("escape") + ("folderId" to folder2)) }
        check(!File(temp, "escape").exists())
        val fresh = handle(source.name)
        nanos += 300_000_000_000L
        reject("expiry") { read(fresh) }
        val again = handle(source.name)
        vault.reset()
        reject("reset") { read(again) }
        val valid = "中文\n📁"
        check(PhoneRelayFileGrants.checkedText(valid) == valid)
        check(PhoneRelayFileGrants.checkedText("z".repeat(16384)).length == 16384)
        for (bad in listOf("", "x\u0000", "\ud800", "字".repeat(5500))) {
            reject("invalid clipboard value") { PhoneRelayFileGrants.checkedText(bad) }
        }
        Files.delete(nested.toPath())
        println("PASS JVM: reset, TTL, inode replacement, symlink swap, 16 KiB UTF-8 clipboard validation")
    } finally {
        Files.walk(temp.toPath()).use { paths -> paths.sorted(Comparator.reverseOrder()).forEach { Files.delete(it) } }
    }
}
