#!/usr/bin/env python3
"""Compile the relevant production Swift branches; transport and app roots are fake."""
import subprocess
import tempfile
from pathlib import Path


def harness(code):
    def section(start, end):
        offset = code.index(start)
        return code[offset:code.index(end, offset + len(start))]

    models = section("  private func aiSettings(", "  private func saveProviderConfigKey(")
    chat = section("  private func chatSnapshot(", "  private func chatAction(")
    send = section('    case "sendChatMessage":', '    case "stopChat":')
    keys = section("  private func key(_ raw:", "\n\n}")
    selected = models + chat + send + keys
    for api in ["UserDefaults", "NSOpenPanel", "URLSession", "FileManager.default.home", "ProcessInfo", "Bundle.main"]:
        if api in selected:
            raise ValueError(f"Isolation boundary changed: {api}")
    return r'''
import Foundation
import Darwin
typealias Map = [String: Any]
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
let dir = root.appendingPathComponent("workspace-phone", isDirectory: true)
let file = dir.appendingPathComponent("config.json")
let fm = FileManager.default

final class Child {
  var isRunning = true
  var environment: [String: String]? = ["OMB_DATA_DIR": dir.path]
}
final class Bridge {
  let serverLock = NSLock()
  var serverStarting = false
  let server: Child? = Child()
  var cfg: Map? = [:]
  var sends = [(path: String, body: Map)]()
  func supportDirectory() throws -> URL { root }
  func keyEntryFor(_ id: String) -> (section: String, label: String)? { nil }
  func request(_ method: String, _ path: String, body: Any? = nil) throws -> Map {
    if method == "POST", let body = body as? Map {
      sends.append((path, body))
      return ["ok": true, "threadId": "thread", "message": ["id":"message"]]
    }
    if path == "/api/config" {
      guard let config = cfg else { throw Self.error("offline") }
      return config
    }
    if path.hasPrefix("/api/instances") {
      let opt: Map = ["id": "model/fast", "effortLevels": ["dynamic"], "contextWindow": 9999]
      let entry: Map = ["instanceId":"fixture", "models": ["options": [opt]],
                        "snapshot": ["state":"ready", "authenticated": false],
                        "cliDefault": "private command"]
      return ["instances": [entry]]
    }
    return [:]
  }
  func settings() throws -> Map { try aiSettings(refresh: true) }
  func snapshot() throws -> Map { try chatSnapshot(["threadId": "thread", "botId": "bot"]) }
  @discardableResult func send(_ args: Map, steering: Bool = false) throws -> Any? {
    switch steering ? "steerQueuedChatMessage" : "sendChatMessage" {
''' + send + '''
    default: throw Self.error("Unexpected case")
    }
  }
''' + keys + "\n" + models + chat + r'''
}

func check(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
  guard try condition() else { throw NSError(domain: "test", code: 1, userInfo:[NSLocalizedDescriptionKey:name]) }
  print("PASS \(name)")
}

func save(_ selection: Map, frequency: String = "auto") throws {
  let raw: Map = ["defaultModelSelection": selection,
                  "ui":["iuiFrequency":frequency, "other":"private ui"],
                  "secret":"private credentials"]
  try JSONSerialization.data(withJSONObject:raw).write(to:file, options:.atomic)
}

func main() throws {
  try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes:[.posixPermissions:0o700])
  let bridge = Bridge()
  let selection: Map = ["instanceId":"fixture", "model":"model/fast", "effort":"dynamic", "token":"private key"]
  try save(selection)
  let data = try bridge.settings()
  try check(data["defaultModel"] as? String == "model/fast" &&
      data["defaultEffort"] as? String == "dynamic" && data["defaultInstanceId"] as? String == "fixture" &&
      data["iuiFrequency"] as? String == "auto", "scoped model & frequency persistence")
  let encoded = try JSONSerialization.data(withJSONObject:data)
  try check(!String(decoding:encoded, as:UTF8.self).contains("private"), "secrets and CLI command excluded")
  let engine = (data["engines"] as? [Map])?.first
  let option = (engine?["options"] as? [Map])?.first
  try check(engine?["authenticated"] as? Bool == false && engine?["isCli"] as? Bool == true &&
      (option?["effortLevels"] as? [String]) == ["dynamic"] && option?["contextWindow"] as? Int == 9999, "live capability projection")
  try save(["instanceId":"fixture","model":"model/other","variant":"small"], frequency:"often")
  try check(try bridge.settings()["defaultVariant"] as? String == "small", "fresh variant readback")
  bridge.cfg = ["defaultModelSelection":selection, "ui":["iuiFrequency":"off"], "features":["showToolCalls":false]]
  try check(try bridge.settings()["defaultEffort"] as? String == "dynamic" && bridge.settings()["iuiFrequency"] as? String == "off", "server fields take priority")
  try check(try bridge.snapshot()["showToolCalls"] as? Bool == false, "snapshot includes explicit false")
  bridge.cfg = ["features":["showToolCalls":true]]
  try check(try bridge.snapshot()["showToolCalls"] as? Bool == true, "snapshot includes explicit true")
  bridge.cfg = nil
  try check(try bridge.snapshot()["showToolCalls"] == nil && bridge.settings()["defaultModel"] is NSNull, "offline yields no confirmation")
  bridge.cfg = [:]
  bridge.server?.isRunning = false
  try check(try bridge.settings()["defaultModel"] is NSNull, "inactive child blocked")
  bridge.server?.isRunning = true
  bridge.server?.environment = ["OMB_DATA_DIR":root.path]
  try check(try bridge.settings()["defaultModel"] is NSNull, "mismatched child data blocked")
  bridge.server?.environment = ["OMB_DATA_DIR":dir.path]
  try save(["instanceId":"fixture","model":"sk-testonly"], frequency:"unknown")
  try check(try bridge.settings()["defaultModel"] is NSNull && bridge.settings()["iuiFrequency"] is NSNull, "secret-like id and unknown frequency withheld")
  try Data(repeating: 65, count: 256 * 1024 + 1).write(to:file)
  try check(try bridge.settings()["defaultModel"] is NSNull, "oversized disk document ignored")
  try Data("broken".utf8).write(to:file)
  try check(try bridge.settings()["defaultModel"] is NSNull, "malformed disk document ignored")
  try save(selection)
  let other = root.appendingPathComponent("original")
  try fm.moveItem(at:file, to:other)
  try fm.createSymbolicLink(at:file, withDestinationURL:other)
  try check(try bridge.settings()["defaultModel"] is NSNull, "linked config ignored")
  try fm.removeItem(at:file)
  try fm.linkItem(at:other, to:file)
  try check(try bridge.settings()["defaultModel"] is NSNull, "hardlinked config ignored")
  try fm.removeItem(at:other)
  let moved = root.appendingPathComponent("moved", isDirectory:true)
  try fm.moveItem(at:dir, to:moved)
  try fm.createSymbolicLink(at:dir, withDestinationURL:moved)
  try check(try bridge.settings()["defaultModel"] is NSNull, "linked workspace ignored")

  var args: Map = ["sendWorkspace":"local","threadId":"thread","botId":"bot","sendId":"000000000000000000000001","text":"note"]
  for mode in ["queue","steer"] {
    args["followUp"] = mode
    try bridge.send(args)
    try check(bridge.sends.last?.path == "/api/bots/bot/messages" && bridge.sends.last?.body["followUp"] as? String == mode, "direct \(mode)")
  }
  func refusal(_ input: Map) -> Bool {
    let before = bridge.sends.count
    do { try bridge.send(input); return false } catch { return before == bridge.sends.count }
  }
  args["goal"] = true
  try check(refusal(args), "reject incompatible goal without posting")
  args["followUp"] = nil
  try bridge.send(args)
  try check(bridge.sends.last?.body["mode"] as? String == "goal", "goal uses canonical wire key")
  args["goal"] = nil
  args["sendWorkspace"] = "mac:other"
  try check(refusal(args), "reject mismatched workspace before posting")
  args["sendWorkspace"] = "local"
  args["groupId"] = "room"
  try check(refusal(args), "reject ambiguous owner")
  args["botId"] = nil
  args["followUp"] = "steer"
  try check(refusal(args), "no unsupported inline group steer")
  args["followUp"] = nil
  try bridge.send(args)
  try check(bridge.sends.last?.path == "/api/groups/room/messages", "send group once")
  try bridge.send(["queueId":"q","sendWorkspace":"local","groupId":"room","threadId":"thread"], steering:true)
  try check(bridge.sends.last?.path == "/api/groups/room/queue/q/steer" &&
      bridge.sends.last?.body.count == 1 && bridge.sends.last?.body["threadId"] as? String == "thread", "steer exact queued group item without text")
}
do { try main() } catch { print("FAIL \(error.localizedDescription)"); exit(1) }
'''


def main():
    bridge = Path(__file__).resolve().parents[2] / "macos_host/macos/Runner/MozeFrontendBridge.swift"
    # Darwin aliases /var to /private/var. Use the canonical project parent
    # for this fixture so O_NOFOLLOW_ANY can exercise a valid directory.
    with tempfile.TemporaryDirectory(prefix="moze-bridge-synthetic-", dir=bridge.parents[3]) as folder:
        root = Path(folder)
        source, binary = root / "main.swift", root / "test"
        source.write_text(harness(bridge.read_text()))
        subprocess.run(["xcrun", "swiftc", str(source), "-o", str(binary)], check=True)
        subprocess.run([str(binary), str(root)], check=True)


if __name__ == "__main__":
    main()

