#!/usr/bin/env python3
"""Exercise actual Swift bridge methods and Android label logic with fixture-only I/O."""
from pathlib import Path
import os, subprocess, tempfile

base = Path(__file__).resolve().parents[2]
native = (base/'macos_host/macos/Runner/MozeFrontendBridge.swift').read_text()
source = (base/'app/src/main/java/com/openmausbot/android/RemoteComputerLink.kt').read_text()
swift = r"""
import Foundation
final class MemoryDefaults {
  var values: [String:String] = [:]
  func set(_ value: String, forKey key: String) { values[key] = value }
  func string(forKey key: String) -> String? { values[key] }
  func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}
final class Fixture {
  let defaults = MemoryDefaults()
  var raw: [String:Any] = [:]
  var requests: [String] = []
  var deleteOK = true
  var companionLock = NSLock()
  var companionProcess: Fixture? { self }
  var isRunning = true
  var companionPort: UInt16 = 8888
  var cachedCompanionAddress: String?
  var writes = 0
  func writeDesktopInfo() { writes += 1 }
  func hostDesktopState() -> [String:Any] { ["running":true] }
  static func error(_ message: String) -> NSError {
    NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey:message])
  }
  func companionControlRequest(_ method:String, _ path:String) throws -> [String:Any] {
    requests.append(method + " " + path)
    if method == "DELETE" && deleteOK && path == "/devices/test-17" { raw["devices"] = [[String:Any]]() }
    return raw
  }
""" + native[native.index("  private static func validPhoneWorkspaceID("):
             native.index("  private func companionPairingOffers(")].replace("UserDefaults.standard", "defaults") + r"""
  func check() throws {
    let ref = UUID().uuidString
    let receipt: [String:Any] = ["ref":ref, "id":"test-17", "confirmed":true, "token":"private-marker"]
    raw = ["devices": [["id":"test-17","name":"PKC110", "lastSeenAt":1234,
                       "createdAt":1200,"pending":false, "tokenHash":"private-marker"] as [String:Any]],
           "connectedDeviceIds":["test-17"], "lan":"127.0.0.1",
           "pairingProgress":["receipt":receipt, "token":"private-marker"]]
    let state = try phoneAccessState(pairingOnly:true)
    precondition(writes == 0 && !String(describing:state).contains("private-marker"))
    let progress = state["pairingProgress"] as! [String: Any]
    precondition((progress["receipt"] as? [String:Any])?["ref"] as? String == ref)
    let row = (state["pairedPhones"] as! [[String:Any]])[0]
    precondition(row["modelName"] as? String == "PKC110" && row["connected"] as? Bool == true)
    precondition(row["lastSeenAt"] as? Int == 1234)
    let rename = try changePairedPhone(["id":"test-17","name":"  文\u{202E}字  "], revoke: false)
    precondition(rename["ok"] as? Bool == true)
    let after = try phoneAccessState()
    let renamed = (after["pairedPhones"] as! [[String:Any]])[0]
    precondition(renamed["modelName"] as? String == "PKC110" && renamed["name"] as? String == "文字")
    precondition(writes == 1)
    for id in ["", "missing", "../invalid", "test-17\n", "test-17?x"] {
      precondition((try? changePairedPhone(["id":id],revoke:true)) == nil)
    }
    raw["devicesUnreadable"] = true
    precondition((try? changePairedPhone(["id":"test-17"],revoke:true)) == nil)
    precondition(!requests.contains(where: { $0.hasPrefix("DELETE") }))
    raw["devicesUnreadable"] = false
    deleteOK = false
    precondition((try? changePairedPhone(["id":"test-17"],revoke:true)) == nil)
    precondition(defaults.values.count == 1)
    deleteOK = true
    let result = try changePairedPhone(["id":"test-17"],revoke:true)
    precondition(result["ok"] as? Bool == true && defaults.values.isEmpty)
    precondition((try? changePairedPhone(["id":"test-17"],revoke:true)) == nil)
    print("PASS: Swift paired phone metadata, no bearer leak, no poll writes, rename and confirmed revocation")
  }
}
try Fixture().check()
"""
with tempfile.TemporaryDirectory(prefix="moze-pairing-") as tmp:
    work = Path(tmp)
    swiftFile = work/'main.swift'
    swiftFile.write_text(swift)
    subprocess.run(['swift',swiftFile], check=True)
    assert '.put("deviceName", pairingLabel(android.os.Build.MODEL, "Android"))' in source
    assert '.put("label", macLabel)' in source and '.put("serverName", macLabel)' in source
    assert 'macName = invite.macName' in source and 'deviceName = invite.deviceName' not in source
    kotlin = source[source.index('    private fun pairingLabel('):source.index('    private fun connectCredential(')] + r"""
fun main() {
   check(pairingLabel(" PKC110 ", "Android") == "PKC110")
   check(pairingLabel("unknown", "Android") == "Android")
   check(pairingLabel(" \n \u202e", "Android") == "Android")
   check(pairingLabel("Mac\u202eBook", "Mac") == "MacBook")
   check(pairingLabel("a".repeat(59)+"\ud83d\ude00", "Android").length == 59)
   println("PASS: Android phone model and Mac label separation, sanitation and Unicode boundary")
}
"""
    kotlinFile = work/'Fixture.kt'
    kotlinFile.write_text(kotlin)
    cache = Path(os.environ.get('GRADLE_USER_HOME',Path.home()/'.gradle'))/'caches/modules-2/files-2.1'
    def jar(group, name):
        return str(sorted((cache/group/name).glob(f'*/*/{name}-[0-9]*.jar'))[-1])
    libs = [jar('org.jetbrains.kotlin',name) for name in ('kotlin-compiler-embeddable','kotlin-stdlib','kotlin-reflect','kotlin-script-runtime')]
    libs.extend([jar('org.jetbrains.kotlinx','kotlinx-coroutines-core-jvm'),jar('org.jetbrains','annotations')])
    subprocess.run(['java','-cp',os.pathsep.join(libs),'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
        '-no-stdlib','-no-reflect','-cp',os.pathsep.join(libs[1:]),'-d',work/'out',kotlinFile],check=True)
    subprocess.run(['java','-cp',str(work/'out')+os.pathsep+libs[1],'FixtureKt'],check=True)
