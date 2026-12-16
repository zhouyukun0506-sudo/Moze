package com.openmausbot.android.feature.flutter

import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.Executors

private fun ByteArray.sha() = MessageDigest.getInstance("SHA-256").digest(this).joinToString("") { "%02x".format(it) }

fun main() {
    val temp = Files.createTempDirectory("moze-transfer-test").toFile().canonicalFile
    try {
        val cache = File(temp,"cache").apply { mkdir() }
        val workspace = File(temp,"workspace").apply { mkdir() }
        val imports = File(workspace,"imports").apply { mkdir() }
        val original = File(imports,"报告.pdf").apply { writeText("existing") }
        val baseline = original.readBytes().sha()
        val payload = ByteArray(350_000) { (it % 241).toByte() }
        val expected = payload.sha()
        fun receive(name: String = original.name, data: ByteArray = payload, size: Long = data.size.toLong(),
                    sha: String? = data.sha(), input: InputStream = data.inputStream(),
                    checkScope: () -> Unit = {}, verifyPeer: () -> Unit = {},
                    progress: (Long,Long) -> Unit = {_,_->}) =
            CompanionInbox.save(cache,workspace,name,input,size,sha,checkScope,verifyPeer,progress)
        fun rejects(reason: String, action: () -> Unit) {
            check(runCatching { action() }.isFailure) { "Should reject: $reason" }
            check(cache.listFiles()!!.isEmpty())
            check(original.readBytes().sha()==baseline)
        }
        for (bad in listOf("",".","../x","/tmp/x","foo\\bar",".hidden","a\nb","b\u202eexe", "x".repeat(270))) {
            rejects("unsafe leaf") { receive(name=bad) }
        }
        rejects("truncated") { receive(size=payload.size+1L) }
        rejects("above advertised size") { receive(size=payload.size-1L) }
        rejects("no size") { receive(size=-1L) }
        rejects("too big") { receive(size=500L*1024*1024+1) }
        rejects("invalid checksum") { receive(sha="bad") }
        rejects("SHA mismatch") { receive(sha="0".repeat(64)) }
        rejects("revocation before commit") { receive(verifyPeer={error("revoked")}) }
        rejects("partial network read") {
            receive(input=object: ByteArrayInputStream(payload) {
                override fun read(b:ByteArray,off:Int,len:Int):Int {
                    if (pos > 0) throw IOException("network changed")
                    return super.read(b,off,len)
                }
            })
        }
        var cancelled=false
        rejects("cancel") { receive(checkScope={check(!cancelled)},progress={bytes,_-> if(bytes>0) cancelled=true}) }
        check(imports.listFiles()!!.toList()==listOf(original))
        println("PASS rejection: unsafe names, length, in-flight interruption, cancellation, revoke, checksum; no temporary/published files")
        val outside = File(temp,"outside").apply {mkdir()}
        val other = File(temp,"other").apply {mkdir()}
        Files.createSymbolicLink(File(other,"imports").toPath(),outside.toPath())
        rejects("linked imports") {
            CompanionInbox.save(cache,other,"a.txt",payload.inputStream(),payload.size.toLong(),null,{},{},{_,_->})
        }
        check(outside.listFiles()!!.isEmpty())
        val samples= mutableListOf<Long>()
        val first=receive(sha=null, progress={v,total->check(total==payload.size.toLong());samples+=v})
        check(!first.duplicate && first.sha256==expected && first.file.readBytes().sha()==expected && first.file!=original)
        check(samples.size>=3 && samples.last()==payload.size.toLong() && samples.zipWithNext().all {it.first<=it.second})
        val repeat=receive()
        check(repeat.duplicate && repeat.file==first.file && repeat.sha256==expected)
        val empty=receive(name="empty",data=byteArrayOf())
        check(empty.file.length()==0L && empty.sha256==byteArrayOf().sha())
        println("PASS copy, SHA readback, progress, empty file, duplicate reuse, same-name collision, linked folder rejected")
        val pool=Executors.newFixedThreadPool(5)
        try {
            val payloads=(1..15).map { "piece-${it%5}".toByteArray() }
            val results=payloads.map { data -> pool.submit<CompanionInbox.Saved> { receive(data=data) } }.map { it.get() }
            check(results.count {!it.duplicate}==5)
            check(results.map{it.file}.distinct().size==5)
            results.zip(payloads).forEach { (receipt,bytes) -> check(receipt.sha256==bytes.sha() && receipt.file.readBytes().sha()==bytes.sha()) }
            check(cache.listFiles()!!.isEmpty() && original.readBytes().sha()==baseline)
            println("PASS 15 concurrent transfers, 5 distinct files verified by SHA-256, 10 de-duplicated with old file intact")
        } finally { pool.shutdownNow() }
        val previousDay = System.currentTimeMillis() - 2L * 24 * 60 * 60 * 1000
        val abandoned = File(cache, "moze-receive-381924.part").apply {
            writeText("synthetic former process")
            check(setLastModified(previousDay))
        }
        val fresh = File(cache, "moze-receive-91286.part").apply { writeText("fresh staging") }
        val unrelated = File(cache, "unrelated.part").apply {
            writeText("other operation")
            check(setLastModified(previousDay))
        }
        val linked = File(cache, "moze-receive-11920.part")
        Files.createSymbolicLink(linked.toPath(), unrelated.toPath())
        val saved = receive(name="cleanup.txt",data="checked".toByteArray())
        check(saved.file.readText()=="checked" && !abandoned.exists()) { "Old abandoned staging was not reclaimed" }
        check(fresh.readText()=="fresh staging" && unrelated.readText()=="other operation" &&
            Files.isSymbolicLink(linked.toPath()) && original.readBytes().sha()==baseline)
        println("PASS recovery after simulated previous process: old owned staging only")

    } finally { temp.deleteRecursively() }
}
