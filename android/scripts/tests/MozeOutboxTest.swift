import CryptoKit
import Foundation

@main struct MozeOutboxTest {
  static func fails(_ work: () throws -> Any) {
    do { _ = try work(); fatalError("Invalid record accepted") } catch { }
  }

  static func main() throws {
    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
      .appendingPathComponent("synthetic-\(UUID().uuidString)")
    let key = SymmetricKey(size: .bits256)
    let scope = ["deviceId":"P1","botId":"B1","threadId":"T1","grantId":UUID().uuidString.lowercased()]
    let scope2 = scope.merging(["grantId":UUID().uuidString.lowercased()]) { _, new in new }
    func run(_ method: String, _ args: [String: Any], _ k: SymmetricKey? = nil) throws -> Any {
      try MozeOutbox.transaction(method, args: args, directory: directory, key: { _ in k ?? key })
    }
    func read(_ s: [String: String]) throws -> [String: Any] {
      try run("readRelayOutbox", ["scope":s]) as! [String:Any]
    }
    let first = try read(scope)
    let id = first["storageId"] as! String
    precondition(id.count == 64 && first["rev"] as? String == "" && first["value"] == nil)
    let second = try read(scope2)
    let id2 = second["storageId"] as! String
    precondition(id2 != id)
    fails { try read(scope.merging(["deviceId":"../outside"]) { _, new in new }) }
    fails { try read(scope.merging(["grantId":"not-a-grant"]) { _, new in new }) }
    fails { try read(scope.merging(["threadId":"other\n"]) { _, new in new }) }
    fails { try read(scope.merging(["unknown":"extra"]) { _, new in new }) }

    let value = "{\"v\":1,\"storageId\":\"\(id)\",\"items\":[{\"text\":\"synthetic-message\"}]}"
    func write(_ rev: String, _ data: Any, _ name: String? = nil) throws -> String {
      try run("writeRelayOutbox",["scope":scope,"storageId":name ?? id,
          "expected":rev,"value":data]) as! String
    }
    fails { try write("",value,id2) }
    fails { try write("",String(repeating:"X",count:262145)) }
    fails { try write("",value.replacingOccurrences(of:id,with:id2)) }
    let rev = try write("",value)
    precondition(rev.count == 64)
    let stored = try read(scope)
    precondition(stored["rev"] as? String == rev && stored["value"] as? String == value)
    fails { try write("",NSNull()) }
    fails { try write("",value) }
    fails { try run("readRelayOutbox",["scope":scope],SymmetricKey(size:.bits256)) }
    let file = directory.appendingPathComponent(id)
    let raw = try Data(contentsOf:file)
    precondition(raw.range(of:Data("synthetic-message".utf8)) == nil)
    let rev2 = try write(rev,value)
    precondition(rev2 != rev)
    let newData = try Data(contentsOf:file)
    try newData.write(to:directory.appendingPathComponent(id2))
    fails { try read(scope2) }
    var modified = newData
    modified[16] ^= 1
    try modified.write(to:file)
    fails { try read(scope) }
    fails { try write(rev2,NSNull()) }
    try newData.write(to:file)
    let cleared = try write(rev2,NSNull())
    precondition(cleared == "" && !FileManager.default.fileExists(atPath:file.path))
    let after = try read(scope)
    precondition(after["value"] == nil && after["rev"] as? String == "")
    try FileManager.default.removeItem(at:directory)
    print("PASS Swift outbox: exact scope, size, CAS, fresh nonces, no plaintext, wrong key/grant, tamper, delete")
  }
}
