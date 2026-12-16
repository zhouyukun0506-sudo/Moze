import Foundation
import CryptoKit

@main struct ReceiverTests {
  static func main() throws {
    let fs = FileManager.default
    let folder = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fs.removeItem(at: folder) }
    let receiver = MozeFileReceiver(directory: folder)
    @discardableResult func send(_ body: [String: Any]) throws -> [String: Any] {
      try receiver.receive(JSONSerialization.data(withJSONObject: body))
    }
    func reject(_ body: [String: Any]) {
      do { try send(body); fatalError("expected rejection") } catch {}
    }
    for name in ["../test", "sub/test", ".hidden", "sub:test", ""] {
      reject(["action":"begin", "name":name])
    }
    func begin() throws -> String { try send(["action":"begin","name":"资料.txt"])["id"] as! String }
    let a = Data(repeating: 255, count: 256*1024)
    let b = Data("🎵".utf8)
    let digest = SHA256.hash(data: a+b).map { String(format:"%02x",$0) }.joined()
    for expected in ["资料.txt", "资料 (1).txt"] {
      let id = try begin()
      reject(["action":"append","id":id,"offset":1,"bytes":"AA=="])
      let urlSafe = a.base64EncodedString().replacingOccurrences(of: "/",with:"_")
      try send(["action":"append","id":id,"offset":0,"bytes":urlSafe])
      try send(["action":"append","id":id,"offset":a.count,"bytes":b.base64EncodedString()])
      let saved = try send(["action":"finish","id":id,"offset":a.count+b.count,"sha256":digest])
      precondition(saved["name"] as? String == expected)
      let contents = try Data(contentsOf: folder.appendingPathComponent(expected))
      precondition(contents == a+b)
    }
    let id = try begin()
    reject(["action":"finish","id":id,"offset":0,"sha256":"bad"])
    try send(["action":"cancel","id":try begin()])
    let remaining = try fs.contentsOfDirectory(atPath:folder.path)
    precondition(remaining.count == 2)
    print("Mac transfer validation passed")
  }
}
