import Foundation
import Darwin

@main
enum MozeDesktop501Tests {
  private enum TestError: Error { case failed(String) }
  private static func check(_ assertion: Bool, _ name: String) throws {
    if !assertion { throw TestError.failed(name) }
    print("PASS · " + name)
  }

  private static func denied(_ name: String, _ action: () throws -> Void) throws {
    do { try action() } catch is MozeDirectoryHistory.Failure {
      print("PASS · " + name)
      return
    }
    throw TestError.failed(name)
  }

  private static func routeTests() throws {
    let local = ["kind":"chat","botId":"fixture-a","threadId":"thread-A"]
    let target = MozeDesktopTarget(local)!
    try check(target.identity == "chat||fixture-a||thread-A|", "stable target identity")
    try check(MozeDesktopTarget(["kind":"chat","botId":"a","groupId":"b","threadId":"t"]) == nil &&
              MozeDesktopTarget(["kind":"terminal","deviceId":"peer","sessionId":"1"]) == nil &&
              MozeDesktopTarget(["kind":"chat","botId":"a","threadId":"../outside"]) == nil &&
              MozeDesktopTarget(["kind":"chat","botId":"a","threadId":"t","extra":"bad"]) == nil,
              "reject malformed, extra and ambiguous route fields")
    try check(target.matches(["kind":"runtime", "event":["threadId":"thread-A","botId":"fixture-a"]]) &&
              target.matches(["kind":"message.patch","threadId":"thread-A"]) &&
              !target.matches(["kind":"runtime","event":["threadId":"thread-B"]]) &&
              !target.matches(["kind":"runtime","event":["threadId":"thread-A","botId":"foreign"]]) &&
              !target.matches(["kind":"runtime","event":["threadId":"thread-A","groupId":"other"]]) &&
              !target.matches(["kind":"runtime","threadId":"elsewhere", "event":["threadId":"thread-A"]]) &&
              !target.matches(["kind":"unexpected","threadId":"thread-A"]) &&
              !target.matches(["kind":"runtime","event":["text":"secret"]]), "SSE restricted by thread and owner")
    let scope = MozeDetachedScope(target: target)
    let ids = ["botId":"fixture-a","threadId":"thread-A","groupId":""]
    try check(scope.allows("getChatSnapshot",args:ids) &&
              scope.allows("saveChatDraft",args:ids.merging(["draftWorkspace":"local"]){$1}) &&
              !scope.allows("saveChatDraft",args:ids.merging(["draftWorkspace":"mac:foreign"]){$1}) &&
              scope.allows("sendChatMessage",args:ids.merging(["sendWorkspace":"local"]){$1}) &&
              !scope.allows("sendChatMessage",args:ids.merging(["threadId":"foreign","sendWorkspace":"local"]){$1}) &&
              !scope.allows("setActiveWorkspace",args:[:]) &&
              !scope.allows("openFile",args:["path":"untrusted"]) &&
              !scope.allows("requestPhoneRelay",args:ids), "local draft, send and method isolation")
    let grant = UUID().uuidString.lowercased()
    let descriptor = ["kind":"terminal","deviceId":"fixture","sessionId":"t01","grantId":grant]
    let terminal = MozeDetachedScope(target: MozeDesktopTarget(descriptor)!)
    let state: [String:Any] = ["v":1,"deviceId":"fixture","delegated":true,"connected":true,
                              "scopes":["terminal"],"grantId":grant,"expiresAt":Date().addingTimeInterval(90).timeIntervalSince1970 * 1000]
    let args: [String:Any] = ["id":"fixture","grantId":grant,"kind":"terminal.read","body":["sessionId":"t01"]]
    try check(!terminal.allows("requestPhoneRelay",args:args), "no terminal access before lease")
    terminal.record("getPhoneRelayState",value:state.merging(["expiresAt":1]){$1})
    try check(!terminal.allows("requestPhoneRelay",args:args), "expired lease denied")
    terminal.record("getPhoneRelayState",value:state)
    try check(terminal.allows("requestPhoneRelay",args:args) &&
              !terminal.allows("requestPhoneRelay",args:args.merging(["body":["sessionId":"other"]]){$1}) &&
              !terminal.allows("requestPhoneRelay",args:args.merging(["kind":"terminal.input"]){$1}) &&
              !terminal.allows("requestPhoneRelay",args:args.merging(["grantId":UUID().uuidString]){$1}) &&
              !terminal.allows("requestPhoneRelay",args:args.merging(["id":"other"]){$1}) &&
              !terminal.allows("getChatSnapshot",args:ids), "one read-only PTY, one device and grant")
    let ticket=UUID().uuidString.lowercased()
    let lookup=["id":"fixture","requestId":ticket]
    try check(!terminal.allows("readPhoneRelay",args:lookup),"reject unissued receipt")
    terminal.record("requestPhoneRelay",value:["v":1,"id":ticket])
    try check(terminal.allows("readPhoneRelay",args:lookup),"own issued receipt")
    let body: [String:Any] = ["sessions":[["id":"t01"],["id":"other"]],"text":"ok"]
    let result = terminal.record("readPhoneRelay",value:["v":1,"body":body,"status":"ok"], args:lookup) as? [String:Any]
    let resultBody = result?["body"] as? [String:Any]
    try check((resultBody?["sessions"] as? [[String:String]]) == [["id":"t01"]],"other PTY metadata redacted")
    terminal.record("getPhoneRelayState",value:state.merging(["delegated":false]){$1})
    try check(!terminal.allows("readPhoneRelay",args:lookup) && !terminal.allows("requestPhoneRelay",args:args),
              "revocation clears tickets and permission")
    let phone = MozeDetachedScope(target: MozeDesktopTarget(["kind":"phone","deviceId":"fixture","botId":"bot",
          "threadId":"thread","grantId":grant])!)
    phone.record("getPhoneRelayState",value:state.merging(["scopes":["chat"]]){$1})
    let call: [String:Any] = ["id":"fixture","grantId":grant,"kind":"chat.send","body":["botId":"bot","threadId":"thread","text":"test"]]
    try check(phone.allows("requestPhoneRelay",args:call) && !phone.allows("requestPhoneRelay",args:args) &&
              !phone.allows("requestPhoneRelay",args:call.merging(["body":["botId":"bot","threadId":"wrong"]]){$1}),
              "phone chat cannot cross targets or access PTY")
    try check(phone.allows("getPhoneAccessState", args:["pairingOnly":true]) &&
              !phone.allows("getPhoneAccessState", args:["pairingOnly":false]) &&
              !phone.allows("getPhoneAccessState", args:["pairingOnly":true,"other":true]),
              "detached lightweight phone refresh does not require full desktop state")
    let progress: [String:Any] = ["id":"fixture","grantId":grant,"kind":"chat.progress",
                                 "body":["botId":"bot","threadId":"thread","cursor":""]]
    let stop = progress.merging(["kind":"chat.stop","body":["botId":"bot","threadId":"thread",
                                                            "runId":String(repeating:"b",count:64)]]){$1}
    try check(!phone.allows("requestPhoneRelay",args:progress) && !phone.allows("requestPhoneRelay",args:stop),
              "legacy grant cannot start progress or stop")
    phone.record("getPhoneRelayState",value:state.merging(["scopes":["chat"],"progress":true]){$1})
    try check(phone.allows("requestPhoneRelay",args:progress) && phone.allows("requestPhoneRelay",args:stop) &&
              !phone.allows("requestPhoneRelay",args:stop.merging(["grantId":UUID().uuidString]){$1}) &&
              !phone.allows("requestPhoneRelay",args:progress.merging(["body":["botId":"bot","threadId":"else","cursor":""]]){$1}) &&
              !phone.allows("requestPhoneRelay",args:stop.merging(["body":["botId":"bot","threadId":"thread","runId":""]]){$1}) &&
              !phone.allows("requestPhoneRelay",args:progress.merging(["body":["botId":"bot","threadId":"thread","cursor":"","other":"x"]]){$1}),
              "503 progress and stop require matching device, grant, thread, schema and active run token")
    var consumed = 0
    for _ in 0..<150 {
      let receipt = UUID().uuidString.lowercased()
      let selection = ["id":"fixture","requestId":receipt]
      phone.record("requestPhoneRelay",value:["v":1,"id":receipt])
      if !phone.allows("readPhoneRelay",args:selection) { throw TestError.failed("lost ticket capacity") }
      _ = phone.record("readPhoneRelay",value:["v":1,"status":"pending"],args:selection)
      if !phone.allows("readPhoneRelay",args:selection) { throw TestError.failed("premature discard") }
      let final = phone.record("readPhoneRelay",value:["v":1,"status":"ok"],args:selection) as? [String:Any]
      if final?["status"] as? String == "ok" { consumed += 1 }
      if phone.allows("readPhoneRelay",args:selection) { throw TestError.failed("stale receipt") }
    }
    try check(consumed == 150,"150 progress turns reuse bounded ticket slots; pending retained and terminal results discarded")
    let index: [String:Any] = ["deviceId":"fixture","rows":[["id":"thread","kind":"thread","botId":"bot"],
      ["id":"another","kind":"thread","botId":"bot"]]]
    let redacted = phone.record("getPairedPhoneSnapshot",value:index) as? [String:Any]
    try check((redacted?["rows"] as? [[String:String]])?.count == 1,"paired index narrowed")
    phone.invalidate()
    try check(!phone.allows("getLanguage",args:[:]),"destroyed scope rejects every call")
  }

  static func main() throws {
    try routeTests()
    let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
    guard root.lastPathComponent.hasPrefix("moze-desktop-501.") else { throw TestError.failed("isolated path") }
    let fs = FileManager.default
    let folder=root.appendingPathComponent("fixture")
    let sub=folder.appendingPathComponent("nested")
    try fs.createDirectory(at:sub,withIntermediateDirectories:true)
    let file=sub.appendingPathComponent("example.swift")
    let original=Data("let title = \"海\"\n".utf8)
    try original.write(to:file)
    let outside=root.appendingPathComponent("outside.txt")
    try Data("untouched".utf8).write(to:outside)
    try fs.createSymbolicLink(at:folder.appendingPathComponent("escape.txt"),withDestinationURL:outside)
    try fs.linkItem(at:outside,to:folder.appendingPathComponent("hardlink.txt"))
    try Data("not for review".utf8).write(to:folder.appendingPathComponent("secret.txt"))
    try Data(repeating:0x61,count:256*1024+1).write(to:folder.appendingPathComponent("huge.txt"))
    try Data([0xff,0x00]).write(to:folder.appendingPathComponent("bad.txt"))
    try Data().write(to:folder.appendingPathComponent("blank.txt"))
    let binding=try MozeDirectoryHistory(url:folder)
    let rows=try binding.listing()["files"] as! [[String:Any]]
    try check(rows.count==2,"skip hard links, aliases, binary, over-limit and credential-like names")
    let id=rows.first(where:{$0["path"] as? String=="nested/example.swift"})!["id"] as! String
    let revision=Data("let title = \"山\"\n".utf8)
    try revision.write(to:file,options:.atomic)
    let changed=try binding.listing()["files"] as! [[String:Any]]
    try check(changed.contains(where:{$0["state"] as? String=="modified"}),"refresh detects external modification")
    let preview=try binding.preview(id:id)
    let receipt=preview["review"] as! String
    try check(preview["before"] as? String == String(decoding:original,as:UTF8.self) &&
      preview["after"] as? String == String(decoding:revision,as:UTF8.self), "read exact content for preview")
    try denied("foreign review token refused") {try binding.apply(id:id,receipt:"foreign",edited:nil)}
    try binding.apply(id:id,receipt:receipt,edited:nil)
    try check(try Data(contentsOf:file)==original,"revert preserves exact original bytes")
    try denied("consume receipt once") {try binding.apply(id:id,receipt:receipt,edited:nil)}
    let edit=try binding.preview(id:id)["review"] as! String
    try binding.apply(id:id,receipt:edit,edited:"reviewed\n")
    try check(try Data(contentsOf:file)==Data("reviewed\n".utf8),"confirmed local edit committed")
    let stale=try binding.preview(id:id)["review"] as! String
    try original.write(to:file,options:.atomic)
    try denied("external changes win over stale save"){try binding.apply(id:id,receipt:stale,edited:"stale")}
    try check(try Data(contentsOf:file)==original,"concurrent content preserved")
    let swap=try binding.preview(id:id)["review"] as! String
    try fs.moveItem(at:sub,to:folder.appendingPathComponent("moved"))
    try fs.createSymbolicLink(at:sub,withDestinationURL:root)
    try denied("swapped parent symlink rejected"){try binding.apply(id:id,receipt:swap,edited:"wrong")}
    try check(try Data(contentsOf:outside)==Data("untouched".utf8),"outside content preserved")
    try fs.moveItem(at:folder,to:root.appendingPathComponent("other"))
    try denied("moved root invalidates binding"){_ = try binding.listing()}
    print("PASS · synthetic files only; native UI/hotkey interaction not exercised")
  }
}
