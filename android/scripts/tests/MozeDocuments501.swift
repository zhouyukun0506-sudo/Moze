import Foundation
import PDFKit

@main
struct MozeDocuments501 {
  private static func rejected(_ block: () throws -> Void) {
    do { try block(); preconditionFailure("A negative case was accepted") } catch {}
  }

  static func main() throws {
    let body = "# Example\n**Moze:**\n```dart\n# code\n  print(42);\n```\n$E=mc^2$\n中文\n"
    let source = Data(body.utf8)
    var writes: [String: Data] = [:]
    func persist(_ bytes: Data, _ name: String) -> URL {
      writes[name] = bytes
      return URL(fileURLWithPath: "/synthetic/" + name)
    }
    for ext in ["md","txt","pdf"] {
      let result = try MozeDocumentOutput.save(["workspace": "local", "threadId":"thread_501", "format":ext],
        transcript: { id in precondition(id == "thread_501"); return source }, persist: persist, reveal: { _ in })
      precondition(result["ok"] as? Bool == true)
      let bytes = writes[result["name"] as! String]!
      if ext == "md" { precondition(bytes == source) }
      if ext == "txt" {
        let text = String(data: bytes, encoding: .utf8)!
        precondition(text.hasPrefix("Example\nMoze:\n") && text.contains("# code\n  print(42);") &&
                     text.contains("$E=mc^2$") && text.contains("中文"))
      }
      if ext == "pdf" {
        let pdf = PDFDocument(data: bytes)!
        precondition(pdf.pageCount == 1 && pdf.string!.contains("Example") && pdf.string!.contains("42"))
      }
    }
    let report = "# Report\n" + (1...420).map { "Line-\($0)-stop" }.joined(separator: "\n")
    let result = try MozeDocumentOutput.save(["workspace":"local","body":report,"format":"pdf"],
        transcript: { _ in preconditionFailure("task made a second read") }, persist: persist, reveal: { _ in })
    let pdf = PDFDocument(data: writes[result["name"] as! String]!)!
    let extracted = pdf.string!
    precondition(pdf.pageCount > 1 && (1...420).allSatisfy {
        extracted.components(separatedBy: "Line-\($0)-stop").count == 2
    })
    for row in [["threadId":"../wrong","format":"pdf","workspace":"local"],
                ["threadId":"t","body":body,"format":"md","workspace":"local"],
                ["threadId":"t","format":"pdf","workspace":"other"],
                ["threadId":"t","format":"html","workspace":"local"],
                ["body":"error","format":"txt","workspace":"local"]] {
      rejected { _ = try MozeDocumentOutput.save(row, transcript: { _ in source }, persist: persist, reveal: { _ in }) }
    }
    precondition(writes.count == 4)
    print("D18 OK: native MD/TXT/PDF with code and math; \(pdf.pageCount) A4 pages, 420 distinct lines exactly once.")

    var uptime = 0.0
    let vault = MozeBackupVisit(clock: { uptime })
    let file = URL(fileURLWithPath: "/synthetic/data.ombbackup")
    let first = vault.beginSelection()
    let second = vault.beginSelection()
    precondition(!vault.select(file, generation: first))
    precondition(vault.select(file, generation: second))
    let stale = try vault.beginPreview()
    let active = try vault.beginPreview()
    let id = UUID().uuidString
    let summary: [String: Any] = ["format":"openmaus.workspace-backup", "version":1, "bytes":2048,
        "files":1,"directories":0,"messages":3,"threads":1,"groups":0,"bots":1,
        "warnings":["private fixture"],"credentials":"not-for-ui"]
    let check: [String: Any] = ["id":id, "summary":summary]
    rejected { _ = try vault.finishPreview(stale, response: check) }
    let projection = try vault.finishPreview(active, response: check)
    let nonce = projection["previewNonce"] as! String
    precondition(projection.count == 8 && projection["credentials"] == nil && projection["warnings"] == nil)
    rejected { _ = try vault.consume(["confirmed":1, "previewNonce":nonce]) }
    rejected { _ = try vault.consume(["confirmed":true, "previewNonce":"wrong"]) }
    let args: [String: Any] = ["confirmed":true, "previewNonce":nonce]
    let staged = try vault.consume(args)
    precondition(staged == id)
    rejected { _ = try vault.consume(args) }
    rejected { _ = try MozeBackupVisit.receipt(["restoreId":"wrong", "restartRequired":true], expected: id) }
    _ = try MozeBackupVisit.receipt(["restoreId":id,"restartRequired":true], expected: id)
    let third = vault.beginSelection()
    precondition(vault.select(file, generation: third))
    let attempt = try vault.beginPreview()
    var invalid = summary
    invalid["bots"] = true
    rejected { _ = try vault.finishPreview(attempt, response: ["id":id, "summary":invalid]) }
    let timed = try vault.finishPreview(attempt, response: check)
    uptime = 301
    rejected { _ = try vault.consume(["confirmed":true, "previewNonce": timed["previewNonce"]!]) }
    print("D20 OK: independent windows, stale preview, typed inventory, confirmation, one-shot, expiry, receipt binding.")
  }
}
