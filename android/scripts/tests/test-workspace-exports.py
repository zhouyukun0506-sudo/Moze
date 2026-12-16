#!/usr/bin/env python3
"""Compile exact Kotlin cache allocation expressions with frozen clock and synthetic payloads."""
import os
import re
import subprocess
import tempfile
from pathlib import Path

android = Path(__file__).resolve().parents[2]
src = android / "app/src/main/java/com/openmausbot/android"

def fixture():
    chat=(src/"feature/chat/ChatFiles.kt").read_text()
    settings=(src/"SettingsData.kt").read_text()
    diag=(src/"DiagnosticsExporter.kt").read_text()
    store=(src/"WorkspaceStore.kt").read_text()
    def after(code,where,marker):
        value=code.split(where,1)[1].split(marker,1)[1].splitlines()[0]
        return value.replace('System.currentTimeMillis()', '123456789L')
    entries=[
        ("markdown",after(chat,'fun shareMarkdown','val item = ' if 'val item = File.createTempFile(' in chat else 'val file = ')),
        ("backup",after(settings,'fun exportWorkspaceBackup','val target = ').replace("backupFolder(context)","folder")),
        ("upload",after(settings,'fun uploadBackup','val staged = ')),
        ("csv",after(settings,'fun exportUsageCsv','val file = ')),
        ("diagnostics",after(diag,'fun build','val archive = ')),
    ]
    for kind,expression in entries:
        assert expression.startswith(("File(","File.createTempFile(","folder.resolve(")),(kind,expression)
    rename = store[store.index('    fun renameActiveFile('):store.index('    /** Deletes one file',store.index('    fun renameActiveFile('))]
    if "Files.delete(old)" in rename:
        rename = rename.replace("Files.delete(old)", "removeSource(old)")
    return r'''
package com.openmausbot.android
import java.io.*
import java.nio.file.*
import java.nio.file.attribute.BasicFileAttributes
import java.util.concurrent.*
class WorkspaceFileException(val code:String,msg:String):Exception(msg)
class Rename(val barrier:CyclicBarrier, val injectFailure:Boolean=false) {
  fun removeSource(source:Path) {
    if(injectFailure) throw IOException("simulated source unlink failure")
    Files.delete(source)
  }
  fun countMessageFilesReferencing(path:String):Int {barrier.await(5,TimeUnit.SECONDS);return 0}
  fun referencedFileMessage(n:Int,a:String)="blocked"
  fun activeFile(path:String)=File(path)
''' + rename + r'''
}
fun main(args:Array<String>) {
 val folder=File(args[0])
 val directory=folder
 val safeTitle="file"; val stamp="20261213-190000"; val from="2026-12-12";val to="2026-12-13"
 var failed=0
 fun test(name:String,create:()->File) {
    val results=(1..3).map{i->create().apply{writeText("payload-$i")}}
    val ok=results.map{it.readText()}==(1..3).map{"payload-$it"}
    if(!ok) failed++
    println((if(ok) "PASS " else "FAIL ") + name + " names=" + results.map{it.name} + " values=" +results.map{it.readText()})
 }
''' + '\n'.join(' test("'+name+'"){'+expr+'}' for name,expr in entries) + r'''
 val pool=Executors.newFixedThreadPool(8)
 var lost=0
 try {
  repeat(20){ trial->
    val b=CyclicBarrier(8)
    val f=(1..8).map {File(folder,"$trial-$it").apply {writeText("payload-$it")}}
    val target=File(folder,"target-$trial")
    val results=f.mapIndexed { i,s -> pool.submit<Boolean>{runCatching {Rename(b).renameActiveFile(s.path,target.name)}.isSuccess} }.map{it.get()}
    val published=(f+target).filter{it.isFile}.map{it.readText()}.toSet()
    if(results.count{it}!=1 || published.size!=8) lost+=8-published.size
  }
 } finally {pool.shutdownNow()}
 if(lost>0) failed++
 println((if(lost==0) "PASS " else "FAIL ")+"parallel rename lost=$lost/160")
 val original=File(folder,"kept").apply{writeText("old")}
 val extra=File(folder,"duplicate")
 val failedDelete=runCatching {Rename(CyclicBarrier(1),true).renameActiveFile(original.path,extra.name)}.isFailure
 if(failedDelete) {
   val ok = original.readText()=="old" && !extra.exists()
   if(!ok) failed++
   println((if(ok) "PASS " else "FAIL ")+"source unlink rollback")
 }
 check(failed==0)
}
'''

def main():
    gradle = Path(os.getenv("GRADLE_USER_HOME",Path.home()/".gradle"))
    lib = sorted((gradle/"wrapper/dists").glob("gradle-*/*/gradle-*/lib"))[-1]
    cp = str(lib/"*")
    java = os.path.join(os.environ["JAVA_HOME"],"bin/java") if os.environ.get("JAVA_HOME") else "java"
    with tempfile.TemporaryDirectory(prefix="moze-jvm-exports-") as temp:
        tmp=Path(temp)
        source=tmp/"Entry.kt"
        source.write_text(fixture())
        subprocess.run([java,"-cp",cp,"org.jetbrains.kotlin.cli.jvm.K2JVMCompiler","-no-reflect","-no-stdlib","-cp",str(next(lib.glob("kotlin-stdlib-[0-9]*.jar"))),str(source),"-d",temp],check=True)
        raise SystemExit(subprocess.run([java,"-cp",cp+":"+temp,"com.openmausbot.android.EntryKt",temp]).returncode)

if __name__=="__main__":
    main()
