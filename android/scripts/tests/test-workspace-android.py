#!/usr/bin/env python3
"""Use real Kotlin implementations on a JVM, substituting only Android's SAF and prefs."""
import os
import subprocess
import tempfile
from pathlib import Path

android = Path(__file__).resolve().parents[2]
src = android / "app/src/main/java/com/openmausbot/android"

def extract(file, start, end):
    s = (src/file).read_text()
    return s[s.index(start):s.index(end,s.index(start)+1)]

def fixture():
    imports = extract("WorkspaceStore.kt","    private fun importInto(", "    private fun active(index:")
    model = extract("LocalLlmManager.kt","    fun importFromUri(", "    fun deleteModel(")
    cache = extract("SurfacesApi.kt","    private fun copyToCache(", "    // -------------------------------------------------------------------- usage")
    safety = extract("SafetyFiles.kt","    private fun checkTransfer(", "    private fun resolveDir(")
    project_check = 'stillCurrent:' in imports
    source = r'''
package com.openmausbot.android
import java.io.*
import java.nio.file.*
import java.util.UUID
import java.util.concurrent.*
import java.security.MessageDigest

class JSONObject {
  private val data=HashMap<String,Any>()
  operator fun get(k:String)=data[k]
  fun optString(k:String)=data[k] as? String ?: ""
  override fun toString()=data.toString()
  fun put(k:String,v:Any?):JSONObject { if (v != null) data[k]=v; return this }
}
class JSONArray : ArrayList<Any>() {
  fun put(v:Any):JSONArray { add(v);return this }
  fun length() = size
}
class WorkspaceFileException(val code:String, message:String) : Exception(message)
class Uri(val file:File, val barrier:CyclicBarrier?=null, val fault:Boolean=false) {
  val scheme="content"
  val path:String? get() = file.absolutePath
  val lastPathSegment:String get() = file.name
  override fun toString() = file.absolutePath
}
object OpenableColumns { const val DISPLAY_NAME="name"; const val SIZE="size" }
class Cursor(val uri:Uri): Closeable {
  fun moveToFirst() = true
  fun getColumnIndex(label:String)=if(label=="name") 0 else 1
  fun getString(i:Int) = uri.file.name
  fun getLong(i:Int) = uri.file.length()
  fun isNull(i:Int) = false
  override fun close() {}
}
class Resolver {
  fun query(uri:Uri, columns:Array<String>, a:Any?,b:Any?,c:Any?):Cursor? = Cursor(uri)
  fun openInputStream(uri:Uri):InputStream? {
    uri.barrier?.await(5,TimeUnit.SECONDS)
    if(uri.fault) return object: InputStream() {
      var index=0
      override fun read():Int { if(index++ >= 3) throw IOException("injected ENOSPC");return 65 }
    }
    return uri.file.inputStream()
  }
}
class Context(val root:File) {
  val contentResolver=Resolver()
  val cacheDir=File(root,"cache").apply { mkdirs() }
  val filesDir=root
  var selected="old"
  fun getSharedPreferences(a:String,b:Int)=this
  fun edit()=this
  fun putString(k:String,v:String):Context {selected=v;return this}
  fun apply() {}
  companion object { const val MODE_PRIVATE=0 }
}
class SafetyPolicy
class Test(val context:Context) {
  val PREFS="test"; val KEY_SELECTED_MODEL="key"
  val root=File(context.filesDir,"workspaces")
  var active="default"
  fun activeRoot()=File(root,active).apply {mkdirs()}
  fun readIndex()=JSONObject().put("activeId",active)
  fun primaryModelsDir(ctx:Context)=File(ctx.root,"models").apply {mkdirs()}
  fun checkWrite(policy:SafetyPolicy,file:File) {}
''' + imports + model + cache + safety + r'''
  fun batch(vararg uris:Uri)=importInto("imports",uris.toList())
  fun switchProject(uri:Uri):JSONObject {
    val pin=activeRoot().absolutePath
    var checks=0
    return importInto("imports",listOf(uri),pin) {
      // Third check is after copy and before exclusive publication.
      if(++checks==3) active="second"
      true
    }
  }
  fun cache(f:File)=copyToCache(context,f)!!
  fun safeCopy(f:File,d:File) {
    val policy=SafetyPolicy()
    checkTransfer(policy,f,d)
    check(copyTree(policy,f,d))
  }
}
fun hash(f:File)=MessageDigest.getInstance("SHA-256").digest(f.readBytes()).joinToString(""){"%02x".format(it)}
fun main(args:Array<String>) {
  val dir=File(args[0])
  fun file(i:Int,name:String="same.txt") = File(File(dir,"inputs/$i").apply{mkdirs()}, name).apply{writeText("payload-$i")}
  var failures=0
  fun test(name:String,body:(Test)->Unit) {
    try { body(Test(Context(File(dir,name))));println("PASS $name") }
    catch(t:Throwable) { failures++;println("FAIL $name: $t");t.printStackTrace(System.out) }
  }
  test("parallel") { h ->
    val barrier=CyclicBarrier(8)
    val pool=Executors.newFixedThreadPool(8)
    val inputs=(0..7).map{file(it)}
    val sources=inputs.map{hash(it)}
    try{
      val jobs=inputs.map{ f -> pool.submit<JSONObject>{h.batch(Uri(f,barrier))}}
      val dirs=jobs.map{(it.get()["paths"] as JSONArray).first() as String}
      val results=dirs.map{hash(File(it))}
      println("android-host input=$sources disk=$results")
      check(dirs.toSet().size == 8 && sources == results && inputs.map{hash(it)} == sources)
    } finally {pool.shutdownNow()}
  }
  test("partial") { h ->
    val a=file(20);val b=file(21);val c=file(22)
    val r=h.batch(Uri(a),Uri(b,fault=true),Uri(c))
    println("partial=$r")
    val disk=File(h.activeRoot(),"imports").listFiles()!!.toList()
    check(disk.map{hash(it)}.sorted() == listOf(hash(a),hash(c)).sorted())
    check(r["count"]==2 && r["failedCount"]==1)
  }
  test("duplicate") { h ->
    val a=file(30);val b=file(31);val c=file(32);c.writeBytes(a.readBytes())
    val r=h.batch(Uri(a),Uri(a),Uri(b),Uri(c))
    println("duplicate=$r")
    check(r["count"]==2 && r["duplicateCount"]==2)
  }
  test("link") { h ->
    val outsider=File(dir,"outsider").apply{mkdir()}
    val link=File(h.activeRoot(),"imports")
    Files.createSymbolicLink(link.toPath(), outsider.toPath())
    val r=runCatching { h.batch(Uri(file(40))) }.getOrNull()
    check(outsider.listFiles()!!.isEmpty() && (r==null || r["count"]==0))
  }
  test("switch-project") { h ->
    val old=h.activeRoot()
    val result=h.switchProject(Uri(file(45)))
    val next=h.activeRoot()
    check(old != next && result["count"]==0 && result["failedCount"]==1 &&
      File(old,"imports").listFiles().orEmpty().isEmpty() && File(next,"imports").listFiles().orEmpty().isEmpty())
  }
  test("model") { h ->
    val original=File(h.primaryModelsDir(h.context),"same.gguf").apply{writeText("old-model")}
    val old=hash(original);val a=file(50,"same.gguf")
    val new=runCatching{h.importFromUri(h.context,Uri(a))}.getOrNull()
    println("old=$old actual="+hash(original))
    check(hash(original)==old && (if(new==null) h.context.selected=="old" else hash(new)==hash(a)))
    val empty=file(51,"empty.gguf").apply{writeBytes(byteArrayOf())}
    check(runCatching{h.importFromUri(h.context,Uri(empty))}.isFailure)
  }
  test("share") { h ->
    val a=file(60);val b=file(61)
    val old=h.cache(a);val new=h.cache(b)
    check(hash(old)==hash(a) && hash(new)==hash(b))
  }
  test("organizer") { h ->
    val a=file(70);val b=file(71)
    val old=hash(b)
    check(runCatching{h.safeCopy(a,b)}.isFailure && hash(b)==old)
    val fresh=File(dir,"copied.txt")
    h.safeCopy(a,fresh);check(hash(a)==hash(fresh))
  }
  check(failures==0) {"$failures file safety test(s) failed"}
}
'''

    if not project_check:
        source=source[:source.index("  fun switchProject(")]+source[source.index("  fun cache("):]
        source=source[:source.index('  test("switch-project")')]+source[source.index('  test("model")'):]
    return source

def main():
    gradle = Path(os.getenv("GRADLE_USER_HOME",Path.home()/".gradle"))
    lib = sorted((gradle/"wrapper/dists").glob("gradle-*/*/gradle-*/lib"))[-1]
    cp = str(lib/"*")
    java = os.path.join(os.environ["JAVA_HOME"],"bin/java") if os.environ.get("JAVA_HOME") else "java"
    with tempfile.TemporaryDirectory(prefix="moze-jvm-files-") as temp:
        tmp=Path(temp)
        source=tmp/"Entry.kt"
        source.write_text(fixture())
        helper=src/"WorkspacePublication.kt"
        subprocess.run([java,"-cp",cp,"org.jetbrains.kotlin.cli.jvm.K2JVMCompiler","-no-reflect","-no-stdlib","-cp",str(next(lib.glob("kotlin-stdlib-[0-9]*.jar"))),str(source),*([str(helper)] if helper.exists() else []),"-d",temp],check=True)
        raise SystemExit(subprocess.run([java,"-cp",cp+":"+temp,"com.openmausbot.android.EntryKt",temp]).returncode)

if __name__=="__main__":
    main()
