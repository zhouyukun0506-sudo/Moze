package com.openmausbot.android.feature.files

import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.Executors

private fun File.digest() = MessageDigest.getInstance("SHA-256").digest(readBytes()).toList()
private fun rejected(label: String, block: () -> Unit) {
    check(runCatching { block() }.isFailure) { "unexpected success: $label" }
}

fun main() {
    val sandbox = Files.createTempDirectory("moze-406-workspace").toFile().canonicalFile
    try {
        val root = File(sandbox, "active").apply { mkdir() }
        val sibling = File(sandbox, "active-new").apply { mkdir() }
        val imports = File(root, "imports").apply { mkdir() }
        val out = File(root, "reports").apply { mkdir() }
        val file = File(imports,"讲义.txt").apply { writeText("alpha") }
        val digest = file.digest()
        var inScope = true
        var referenced = false
        val ops = WorkspaceFileActions(root, { inScope }, { referenced })
        fun args(op: String, src: File = file, dir: File = out) = mapOf(
            "workspaceRoot" to root.path, "operation" to op, "path" to src.path,
            "directory" to dir.path, "expectedModified" to src.lastModified(), "expectedSize" to src.length())
        fun mutate(op: String, src: File = file, dir: File = out) =
            File(ops.mutate(args(op, src, dir))["path"] as String)
        val foreign = File(sibling, "other.txt").apply { writeText("must remain") }
        val foreignDigest = foreign.digest()
        rejected("out of scope") { mutate("copy",foreign) }
        rejected("destination outside") { mutate("move",file,sibling) }
        rejected("parent segments") { mutate("copy",file,File(imports,"../reports")) }
        rejected("invented restore") { mutate("restore") }
        rejected("mistyped command") { mutate("delete") }
        rejected("mismatch root") { ops.mutate(args("trash") + ("workspaceRoot" to sibling.path)) }
        rejected("stale item") { ops.mutate(args("move") + ("expectedSize" to 42L)) }
        inScope = false
        rejected("offline") { mutate("trash") }
        inScope = true
        val symlink = File(root,"alias")
        Files.createSymbolicLink(symlink.toPath(),sibling.toPath())
        rejected("linked destination") { mutate("copy", file, symlink) }
        rejected("linked source") { mutate("move", File(symlink, "other.txt")) }
        referenced = true
        rejected("chat reference move") { mutate("move") }
        rejected("chat reference trash") { mutate("trash") }
        referenced = false
        check(foreign.digest() == foreignDigest && file.digest()==digest)
        println("PASS current-root, source metadata, traversal, symlink and transcript guards")

        val revokedTarget = File(out, file.name)
        val revoked = WorkspaceFileActions(root, { !revokedTarget.exists() }, { false })
        for (op in listOf("move", "copy")) {
            rejected("scope revoked on publication") { revoked.mutate(args(op)) }
            check(file.digest() == digest && !revokedTarget.exists() && out.listFiles()!!.isEmpty())
        }
        println("PASS revoke after publication: no destination, no shared inode, source SHA-256 intact")
        val existing = File(out,file.name).apply { writeText("keep") }
        val keepDigest = existing.digest()
        val copy = mutate("copy")
        check(copy != existing && copy.digest()==digest && file.digest()==digest && existing.digest()==keepDigest)
        val moved = mutate("move")
        check(moved != existing && moved != copy && moved.digest()==digest && !file.exists())
        val trashed = mutate("trash",moved)
        check(!moved.exists() && trashed.digest()==digest)
        val afterRestart = WorkspaceFileActions(root, {true}, {false})
        val inventory = afterRestart.snapshot()["trashedFiles"] as List<*>
        check((inventory.single() as Map<*, *>)["path"] == trashed.path)
        moved.writeText("new content")
        val restored = File(afterRestart.mutate(args("restore",trashed))["path"] as String)
        check(restored.parentFile==out && restored.digest()==digest && !trashed.exists())
        check(moved.readText()=="new content" && existing.digest()==keepDigest)
        check((afterRestart.snapshot()["trashedFiles"] as List<*>).isEmpty())
        println("PASS conflict-safe copy/move, durable trash, restore with collision verified by SHA-256")

        val pool = Executors.newFixedThreadPool(4)
        try {
            val copies = (1..10).map { pool.submit<File> { WorkspaceFileActions(root, {true}, {false}).let {
                File(it.mutate(args("copy", copy))["path"] as String)
            } } }.map { it.get() }
            check(copies.toSet().size == 10 && copies.all { it.digest()==digest })
            check(out.listFiles()!!.none { it.name.startsWith(".") })
        } finally {
            pool.shutdownNow()
        }
        val change = args("move", copy)
        copy.writeText("updated during selection")
        rejected("selected item replaced") { ops.mutate(change) }
        check(copy.readText()=="updated during selection")
        println("PASS 10 parallel collision-safe copies, no temporary files, stale selection blocked")
        // Android may alias /data/user/0 to /data/data. Trust the system
        // container prefix only, not links at the workspace or inside it.
        val actual = File(sandbox,"data/data/app/files/workspaces/alpha").apply { mkdirs() }
        val androidAlias = File(sandbox,"data/user/0")
        androidAlias.parentFile.mkdirs()
        Files.createSymbolicLink(androidAlias.toPath(),File(sandbox,"data/data").toPath())
        val trusted = File(androidAlias,"app/files/workspaces/alpha")
        val item = File(trusted,"note.txt").apply { writeText("plain") }
        val aliasOps = WorkspaceFileActions(trusted,{true},{false})
        check(aliasOps.snapshot()["workspaceRoot"]==trusted.path)
        val result = aliasOps.mutate(args("copy",item,trusted) + ("workspaceRoot" to trusted.path))
        check(File(result["path"] as String).digest()==item.digest())
        val fake = File(actual.parentFile,"alias")
        Files.createSymbolicLink(fake.toPath(),actual.toPath())
        rejected("linked project root") { WorkspaceFileActions(fake,{true},{false}).snapshot() }
        println("PASS trusted Android storage prefix alias, reject workspace symlink")
    } finally {
        sandbox.deleteRecursively()
    }
}
