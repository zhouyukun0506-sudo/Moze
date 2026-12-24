import Foundation
import CryptoKit

/// Durable per-workspace commit ledger and read-only reconciler for workspace
/// file operations initiated with an `actionId`. Pure Foundation/Darwin so the
/// exact shipped code is unit-testable outside Flutter.
///
/// Every ledgered mutation persists a pre-execution intent bound to workspace,
/// operation, source path + content sha256 + version, target directory and
/// confirmation scope before touching user files. Reconcile without a matching
/// receipt or durable intent never claims success from lookalike candidates.
enum MozeFileActionLedger {
  enum Failure: Error, LocalizedError {
    case coded(code: String, message: String)

    var errorDescription: String? {
      switch self { case .coded(_, let message): return message }
    }

    var code: String {
      switch self { case .coded(let code, _): return code }
    }
  }

  static let folderName = ".moze-action-receipts"

  static func actionId(_ raw: Any?, required: Bool = false) throws -> String? {
    if raw == nil || raw is NSNull {
      if required { throw Failure.coded(code: "invalid_action_id", message: "缺少核对动作 ID。") }
      return nil
    }
    guard let value = raw as? String, !value.isEmpty, value.utf8.count <= 80,
          value.unicodeScalars.allSatisfy({
            ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") ||
            ($0 >= "0" && $0 <= "9") || $0 == "-" || $0 == "_"
          }) else {
      throw Failure.coded(code: "invalid_action_id", message: "动作 ID 格式无效。")
    }
    return value
  }

  static func fileVersion(_ path: String) -> (size: Int64, modified: Int64)? {
    var info = stat()
    guard Darwin.lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    let ms = Int64(info.st_mtimespec.tv_sec) * 1000 + Int64(info.st_mtimespec.tv_nsec / 1_000_000)
    return (info.st_size, ms)
  }

  static func pathExists(_ path: String) -> Bool {
    var info = stat()
    return Darwin.lstat(path, &info) == 0
  }

  private static func insideRoot(_ path: String, root: URL) -> Bool {
    if path.hasPrefix(root.path + "/") && !path.contains("/../") && !path.hasSuffix("/..") && !path.contains("\0") {
      return true
    }
    let cr = canonPath(root.path)
    let cp = canonPath(path)
    return cp.hasPrefix(cr + "/") && !cp.contains("/../") && !cp.hasSuffix("/..")
  }

  private static func canonPath(_ p: String) -> String {
    if p.isEmpty { return "" }
    return URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path
  }

  static func ledgerDirectory(root: URL) throws -> URL {
    let dir = root.appendingPathComponent(folderName, isDirectory: true)
    if !pathExists(dir.path) {
      do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
      } catch {
        if !pathExists(dir.path) {
          throw Failure.coded(code: "ledger_unavailable", message: "动作回执目录不可用。")
        }
      }
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    }
    var info = stat()
    guard Darwin.lstat(dir.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
      throw Failure.coded(code: "ledger_unavailable", message: "动作回执目录无效。")
    }
    return dir
  }

  private static func writeJsonObject(root: URL, fileName: String, obj: [String: Any]) throws {
    let dir = try ledgerDirectory(root: root)
    let finalURL = dir.appendingPathComponent(fileName)
    let tmpURL = dir.appendingPathComponent(".rcpt-\(UUID().uuidString).tmp")
    let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    guard FileManager.default.createFile(atPath: tmpURL.path, contents: nil,
                                         attributes: [.posixPermissions: 0o600]) else {
      throw Failure.coded(code: "ledger_unavailable", message: "动作回执写入失败。")
    }
    do {
      let handle = try FileHandle(forWritingTo: tmpURL)
      try handle.write(contentsOf: data)
      try handle.synchronize()
      try handle.close()
      guard Darwin.rename(tmpURL.path, finalURL.path) == 0 else {
        throw Failure.coded(code: "ledger_unavailable", message: "动作回执提交失败。")
      }
    } catch {
      try? FileManager.default.removeItem(at: tmpURL)
      throw error
    }
  }

  static func loadReceipt(root: URL, actionId: String) -> [String: Any]? {
    loadJsonObject(root: root, fileName: "\(actionId).json", actionId: actionId, recordType: "receipt")
  }

  static func loadIntent(root: URL, actionId: String) -> [String: Any]? {
    loadJsonObject(root: root, fileName: "\(actionId).intent.json", actionId: actionId, recordType: "intent")
  }

  private static func loadJsonObject(root: URL, fileName: String, actionId: String, recordType: String) -> [String: Any]? {
    let dir = root.appendingPathComponent(folderName, isDirectory: true)
    let file = dir.appendingPathComponent(fileName)
    var info = stat()
    guard Darwin.lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    guard let data = try? Data(contentsOf: file, options: [.mappedIfSafe]),
          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          obj["actionId"] as? String == actionId else { return nil }
    if recordType == "receipt" {
      if let rt = obj["recordType"] as? String, rt != "receipt" { return nil }
    } else if obj["recordType"] as? String != recordType {
      return nil
    }
    return obj
  }

  static func writeReceipt(root: URL, receipt: [String: Any]) throws {
    guard let id = receipt["actionId"] as? String else { return }
    var obj = receipt
    if obj["recordType"] == nil { obj["recordType"] = "receipt" }
    try writeJsonObject(root: root, fileName: "\(id).json", obj: obj)
  }

  private static func writeIntent(root: URL, intent: [String: Any]) throws {
    guard let id = intent["actionId"] as? String else { return }
    try writeJsonObject(root: root, fileName: "\(id).intent.json", obj: intent)
  }

  private static func removeIntent(root: URL, actionId: String) {
    let url = root.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent("\(actionId).intent.json")
    try? FileManager.default.removeItem(at: url)
  }

  static func sha256OfFile(_ path: String) -> String? {
    guard fileVersion(path) != nil, let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
      return nil
    }
    defer { try? handle.close() }
    let expected = fileVersion(path)!.size
    var h = SHA256()
    var total: Int64 = 0
    while true {
      let chunk = handle.readData(ofLength: 1024 * 1024)
      if chunk.isEmpty { break }
      total += Int64(chunk.count)
      if total > expected { return nil }
      h.update(data: chunk)
    }
    guard total == expected else { return nil }
    return h.finalize().map { String(format: "%02x", $0) }.joined()
  }

  static func receiptOnDisk(_ receipt: [String: Any], root: URL) -> Bool {
    guard let resultPath = receipt["path"] as? String, insideRoot(resultPath, root: root),
          let expectedSize = (receipt["size"] as? NSNumber)?.int64Value,
          let expectedModified = (receipt["modified"] as? NSNumber)?.int64Value,
          let current = fileVersion(resultPath),
          current.size == expectedSize, current.modified == expectedModified else { return false }
    let op = receipt["operation"] as? String ?? ""
    if op != "copy" && op != "createText", let sourcePath = receipt["sourcePath"] as? String, pathExists(sourcePath) {
      return false
    }
    if let sha = receipt["sha256"] as? String {
      guard let actual = sha256OfFile(resultPath), actual == sha else { return false }
    }
    if let dirKey = receipt["targetDirKey"] as? String, !dirKey.isEmpty, op != "trash", op != "restore" {
      let parent = (resultPath as NSString).deletingLastPathComponent
      if canonPath(parent) != canonPath(dirKey) { return false }
    }
    return true
  }

  static func resultMap(_ receipt: [String: Any], deduplicated: Bool) -> [String: Any] {
    [
      "path": receipt["path"] as? String ?? "",
      "name": receipt["name"] as? String ?? "",
      "size": (receipt["size"] as? NSNumber)?.int64Value ?? 0,
      "modified": (receipt["modified"] as? NSNumber)?.int64Value ?? 0,
      "actionId": receipt["actionId"] as? String ?? "",
      "executionCount": (receipt["executionCount"] as? NSNumber)?.int64Value ?? 1,
      "deduplicated": deduplicated,
      "verified": true,
    ]
  }

  static func resultMapWithSha(_ receipt: [String: Any], deduplicated: Bool) -> [String: Any] {
    var out = resultMap(receipt, deduplicated: deduplicated)
    if let sha = receipt["sha256"] as? String { out["sha256"] = sha }
    return out
  }

  static func sha256Hex(_ data: Data) -> String {
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func safeExportName(_ name: String) -> Bool {
    if name.isEmpty || name.hasPrefix(".") || name.utf8.count > 120 { return false }
    for scalar in name.unicodeScalars {
      if scalar.value < 32 || scalar == "/" || scalar == "\\" || scalar == ":" { return false }
    }
    let parts = name.split(separator: ".")
    guard parts.count >= 2, let ext = parts.last?.lowercased() else { return false }
    return ["txt", "md", "csv"].contains(ext)
  }

  private static func verifyDirectoryChain(root: URL, directory: String) -> Bool {
    guard directory == root.path || insideRoot(directory, root: root) else { return false }
    let rel = directory == root.path ? "" : String(directory.dropFirst(root.path.count + 1))
    let parts = rel.isEmpty ? [] : rel.split(separator: "/").map(String.init)
    if parts.count > 2 || parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") || $0 == ".." }) { return false }
    var current = root.path
    for part in parts {
      current += "/" + part
      var info = stat()
      guard Darwin.lstat(current, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return false }
    }
    return true
  }

  /// Creates a brand-new txt/md/csv file inside root without overwriting and
  /// verifies SHA-256 by reading the published file back from disk.
  static func createWorkspaceText(root: URL, args: [String: Any]) throws -> [String: Any] {
    let id = try actionId(args["actionId"])
    let name = args["fileName"] as? String ?? ""
    guard safeExportName(name) else {
      throw Failure.coded(code: "invalid_file_name", message: "导出文件名无效（仅支持 txt/md/csv）。")
    }
    let directory = (args["directory"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? root.path
    guard verifyDirectoryChain(root: root, directory: directory) else {
      throw Failure.coded(code: "workspace_changed", message: "目标目录不在当前工作区或不可用。")
    }
    let text = args["text"] as? String ?? ""
    guard let data = text.data(using: .utf8), data.count <= 4 * 1024 * 1024 else {
      throw Failure.coded(code: "file_action_failed", message: "导出内容过大。")
    }
    let expectedSha = sha256Hex(data)
    if let id, let existing = loadReceipt(root: root, actionId: id) {
      let sameDir = canonPath(((existing["path"] as? String) as NSString?)?.deletingLastPathComponent ?? "") == canonPath(directory)
      if existing["operation"] as? String == "createText",
         existing["sha256"] as? String == expectedSha, sameDir, receiptOnDisk(existing, root: root) {
        return resultMapWithSha(existing, deduplicated: true)
      }
      throw Failure.coded(code: "action_receipt_mismatch", message: "原导出动作回执不一致，未重复写入。")
    }
    let dot = (name as NSString).pathExtension
    let stem = (name as NSString).deletingPathExtension
    let ext = dot.isEmpty ? "" : ".\(dot)"
    let dirFd = Darwin.open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard dirFd >= 0 else { throw Failure.coded(code: "file_action_failed", message: "目标目录不可用。") }
    defer { Darwin.close(dirFd) }
    let tmpLeaf = ".moze-write-\(UUID().uuidString).tmp"
    let tmpFd = Darwin.openat(dirFd, tmpLeaf, O_CREAT | O_EXCL | O_CLOEXEC | O_WRONLY | O_NOFOLLOW, 0o600)
    guard tmpFd >= 0 else { throw Failure.coded(code: "file_action_failed", message: "临时文件创建失败。") }
    var closedTmp = false
    var publishedPath: String?
    defer {
      if !closedTmp { Darwin.close(tmpFd) }
      if publishedPath == nil { Darwin.unlinkat(dirFd, tmpLeaf, 0) }
    }
    var offset = 0
    let bytes = [UInt8](data)
    while offset < bytes.count {
      let n = bytes.withUnsafeBytes { buf -> Int in
        Darwin.write(tmpFd, buf.baseAddress!.advanced(by: offset), min(bytes.count - offset, 262144))
      }
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { throw Failure.coded(code: "file_action_failed", message: "写入失败。") }
      offset += n
    }
    guard Darwin.fsync(tmpFd) == 0 else { throw Failure.coded(code: "file_action_failed", message: "落盘同步失败。") }
    closedTmp = true
    Darwin.close(tmpFd)
    for i in 0..<10000 {
      let leaf = i == 0 ? name : "\(stem) (\(i))\(ext)"
      if Darwin.renameatx_np(dirFd, tmpLeaf, dirFd, leaf, UInt32(RENAME_EXCL)) == 0 {
        publishedPath = directory + "/" + leaf
        break
      }
      if errno != EEXIST { throw Failure.coded(code: "file_action_failed", message: "文件保存失败。") }
    }
    guard let finalPath = publishedPath, let ver = fileVersion(finalPath),
          let back = try? Data(contentsOf: URL(fileURLWithPath: finalPath)),
          back.count == data.count, sha256Hex(back) == expectedSha else {
      throw Failure.coded(code: "file_create_failed", message: "导出文件回读校验未通过。")
    }
    let receipt: [String: Any] = [
      "actionId": id ?? "text-\(Int64(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))",
      "recordType": "receipt",
      "operation": "createText", "sourcePath": finalPath, "workspaceRoot": canonPath(root.path),
      "targetDirKey": canonPath(directory), "path": finalPath,
      "name": (finalPath as NSString).lastPathComponent, "size": ver.size, "modified": ver.modified,
      "expectedSize": ver.size, "expectedModified": ver.modified,
      "sha256": expectedSha, "committedAtMs": Int64(Date().timeIntervalSince1970 * 1000), "executionCount": 1,
    ]
    if id != nil { try writeReceipt(root: root, receipt: receipt) }
    return resultMapWithSha(receipt, deduplicated: false)
  }

  static func isSha256Hex(_ s: String) -> Bool {
    s.utf8.count == 64 && s.unicodeScalars.allSatisfy {
      ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f")
    }
  }

  /// Persists a pre-execution intent credential without running the mutation.
  static func prepareIntent(root: URL, args: [String: Any]) throws -> [String: Any] {
    let id = try actionId(args["actionId"], required: true)!
    let operation = args["operation"] as? String ?? ""
    let sourcePath = args["path"] as? String ?? ""
    let directory = args["directory"] as? String
    let confirmationScope = args["confirmationScope"] as? String ?? ""
    let expectedSha = (args["expectedSha256"] as? String)?.lowercased() ?? ""
    let expectedSize = (args["expectedSize"] as? NSNumber)?.int64Value ?? -1
    let expectedModified = (args["expectedModified"] as? NSNumber)?.int64Value ?? -1
    guard isSha256Hex(expectedSha), expectedSize >= 0, let ver = fileVersion(sourcePath),
          ver.size == expectedSize, ver.modified == expectedModified,
          let sourceSha = sha256OfFile(sourcePath), sourceSha == expectedSha else {
      throw Failure.coded(code: "file_version_conflict", message: "文件版本或内容与确认不一致。")
    }
    let intent = intentMap(actionId: id, operation: operation, root: root, sourcePath: sourcePath,
                           directory: directory, expectedSize: expectedSize, expectedModified: expectedModified,
                           sourceSha256: expectedSha, confirmationScope: confirmationScope, publishedPath: nil)
    try writeIntent(root: root, intent: intent)
    return intent
  }

  private static func targetDirKey(operation: String, directory: String?, resultPath: String? = nil) -> String {
    if operation == "trash" || operation == "restore" { return "" }
    if let directory, !directory.isEmpty { return canonPath(directory) }
    if let resultPath { return canonPath((resultPath as NSString).deletingLastPathComponent) }
    return ""
  }

  static func recordCommitted(root: URL, actionId: String, operation: String,
                              sourcePath: String, resultPath: String, name: String,
                              deduplicated: Bool, directory: String? = nil,
                              expectedSize: Int64? = nil, expectedModified: Int64? = nil,
                              sourceSha256: String? = nil, confirmationScope: String? = nil) throws -> [String: Any] {
    guard insideRoot(resultPath, root: root), let version = fileVersion(resultPath),
          let fileSha = sha256OfFile(resultPath) else {
      throw Failure.coded(code: "ledger_unavailable", message: "文件结果回读失败。")
    }
    if let sourceSha256, sourceSha256 != fileSha {
      throw Failure.coded(code: "file_receipt_pending", message: "结果文件内容摘要与确认版本不一致，保持待核实。")
    }
    let receipt: [String: Any] = [
      "actionId": actionId, "recordType": "receipt", "operation": operation,
      "workspaceRoot": canonPath(root.path), "sourcePath": canonPath(sourcePath),
      "targetDirKey": targetDirKey(operation: operation, directory: directory, resultPath: resultPath),
      "path": resultPath, "name": name, "size": version.size, "modified": version.modified,
      "expectedSize": expectedSize ?? version.size,
      "expectedModified": expectedModified ?? version.modified,
      "sha256": fileSha, "sourceSha256": sourceSha256 ?? fileSha,
      "confirmationScope": confirmationScope ?? "",
      "committedAtMs": Int64(Date().timeIntervalSince1970 * 1000), "executionCount": 1,
    ]
    try writeReceipt(root: root, receipt: receipt)
    return resultMapWithSha(receipt, deduplicated: deduplicated)
  }

  private static func intentMatchesRequest(_ intent: [String: Any], root: URL, operation: String,
                                           sourcePath: String, directory: String?,
                                           expectedSize: Int64, expectedModified: Int64,
                                           expectedSha256: String?, confirmationScope: String?) -> Bool {
    guard intent["operation"] as? String == operation,
          canonPath(intent["workspaceRoot"] as? String ?? "") == canonPath(root.path),
          canonPath(intent["sourcePath"] as? String ?? "") == canonPath(sourcePath),
          targetDirKey(operation: operation, directory: intent["targetDirKey"] as? String) ==
            targetDirKey(operation: operation, directory: directory),
          (intent["expectedSize"] as? NSNumber)?.int64Value == expectedSize,
          (intent["expectedModified"] as? NSNumber)?.int64Value == expectedModified,
          (intent["confirmationScope"] as? String ?? "") == (confirmationScope ?? "") else { return false }
    if let expectedSha256, !expectedSha256.isEmpty {
      return intent["sourceSha256"] as? String == expectedSha256.lowercased()
    }
    return true
  }

  private static func receiptMatchesRequest(_ receipt: [String: Any], root: URL, operation: String,
                                            sourcePath: String, directory: String?,
                                            expectedSize: Int64, expectedModified: Int64,
                                            expectedSha256: String?, confirmationScope: String?) -> Bool {
    guard let ws = receipt["workspaceRoot"] as? String, canonPath(ws) == canonPath(root.path),
          receipt["operation"] as? String == operation,
          canonPath(receipt["sourcePath"] as? String ?? "") == canonPath(sourcePath),
          canonPath(receipt["targetDirKey"] as? String ?? "") == targetDirKey(operation: operation, directory: directory),
          (receipt["expectedSize"] as? NSNumber)?.int64Value == expectedSize,
          (receipt["expectedModified"] as? NSNumber)?.int64Value == expectedModified,
          (receipt["confirmationScope"] as? String ?? "") == (confirmationScope ?? "") else { return false }
    if let expectedSha256, !expectedSha256.isEmpty {
      return receipt["sha256"] as? String == expectedSha256.lowercased()
    }
    return true
  }

  private static func intentMap(actionId: String, operation: String, root: URL, sourcePath: String,
                                directory: String?, expectedSize: Int64, expectedModified: Int64,
                                sourceSha256: String, confirmationScope: String, publishedPath: String?) -> [String: Any] {
    var out: [String: Any] = [
      "actionId": actionId, "recordType": "intent", "operation": operation,
      "workspaceRoot": canonPath(root.path), "sourcePath": canonPath(sourcePath),
      "targetDirKey": targetDirKey(operation: operation, directory: directory),
      "expectedSize": expectedSize, "expectedModified": expectedModified,
      "sourceSha256": sourceSha256, "confirmationScope": confirmationScope,
      "createdAtMs": Int64(Date().timeIntervalSince1970 * 1000),
    ]
    if let publishedPath { out["publishedPath"] = publishedPath }
    return out
  }

  /// Full ledgered execution: pre-execution durable intent, source sha256 gate,
  /// published-path checkpoint, and bound commit receipt. Existing intent with
  /// unproven outcome is never blindly re-executed.
  static func mutateWithLedger(root: URL, args: [String: Any],
                               perform: (_ onPublished: @escaping (String) throws -> Void) throws -> [String: Any]) throws -> [String: Any] {
    let id = try actionId(args["actionId"], required: true)!
    let operation = args["operation"] as? String ?? ""
    let sourcePath = args["path"] as? String ?? ""
    let directory = args["directory"] as? String
    let confirmationScope = args["confirmationScope"] as? String
    let expectedShaArg = (args["expectedSha256"] as? String)?.lowercased()
    let expectedSize = (args["expectedSize"] as? NSNumber)?.int64Value ?? -1
    let expectedModified = (args["expectedModified"] as? NSNumber)?.int64Value ?? -1

    if let existing = loadReceipt(root: root, actionId: id) {
      guard receiptMatchesRequest(existing, root: root, operation: operation, sourcePath: sourcePath,
                                  directory: directory, expectedSize: expectedSize,
                                  expectedModified: expectedModified, expectedSha256: expectedShaArg,
                                  confirmationScope: confirmationScope),
            receiptOnDisk(existing, root: root) else {
        throw Failure.coded(code: "action_receipt_mismatch", message: "原动作回执与当前请求绑定或文件状态不一致，需人工核对。")
      }
      return resultMapWithSha(existing, deduplicated: true)
    }
    if let intent = loadIntent(root: root, actionId: id) {
      guard intentMatchesRequest(intent, root: root, operation: operation, sourcePath: sourcePath,
                                 directory: directory, expectedSize: expectedSize,
                                 expectedModified: expectedModified, expectedSha256: expectedShaArg,
                                 confirmationScope: confirmationScope) else {
        throw Failure.coded(code: "action_receipt_mismatch", message: "动作 ID 绑定的源版本或目标与本次请求不一致，未重试。")
      }
      let rec = try reconcile(root: root, operation: operation, sourcePath: sourcePath,
                              directory: directory, expectedSize: expectedSize,
                              expectedModified: expectedModified, actionId: id,
                              expectedSha256: expectedShaArg, confirmationScope: confirmationScope)
      if rec["state"] as? String == "completed", rec["verified"] as? Bool == true {
        return rec
      }
      throw Failure.coded(code: "action_unverified", message: "存在上次未完成核实的动作凭证，保持待核实且未自动重试。")
    }

    guard let expectedShaArg, isSha256Hex(expectedShaArg), expectedSize >= 0, let ver = fileVersion(sourcePath),
          ver.size == expectedSize, ver.modified == expectedModified,
          let sourceSha = sha256OfFile(sourcePath) else {
      throw Failure.coded(code: "file_version_conflict", message: "文件内容摘要在确认后缺失或已被修改，本次未执行。")
    }
    if sourceSha != expectedShaArg {
      throw Failure.coded(code: "file_version_conflict", message: "文件内容在确认后已变化（内容摘要不一致），本次未执行。")
    }

    try writeIntent(root: root, intent: intentMap(
      actionId: id, operation: operation, root: root, sourcePath: sourcePath, directory: directory,
      expectedSize: expectedSize, expectedModified: expectedModified, sourceSha256: sourceSha,
      confirmationScope: confirmationScope ?? "", publishedPath: nil))

    let outcome: [String: Any]
    do {
      outcome = try perform { publishedPath in
        try writeIntent(root: root, intent: intentMap(
          actionId: id, operation: operation, root: root, sourcePath: sourcePath, directory: directory,
          expectedSize: expectedSize, expectedModified: expectedModified, sourceSha256: sourceSha,
          confirmationScope: confirmationScope ?? "", publishedPath: publishedPath))
      }
    } catch {
      let sourceStillIntact = fileVersion(sourcePath).map { $0.size == expectedSize && $0.modified == expectedModified } == true &&
        sha256OfFile(sourcePath) == sourceSha
      if sourceStillIntact {
        removeIntent(root: root, actionId: id)
      }
      if let failure = error as? Failure, failure.code == "file_version_conflict" { throw error }
      throw error
    }

    guard let resultPath = outcome["path"] as? String, let name = outcome["name"] as? String,
          insideRoot(resultPath, root: root) else {
      throw Failure.coded(code: "file_receipt_pending", message: "文件结果路径回读失败，保持待核实。")
    }
    do {
      return try recordCommitted(
        root: root, actionId: id, operation: operation, sourcePath: sourcePath,
        resultPath: resultPath, name: name, deduplicated: false, directory: directory,
        expectedSize: expectedSize, expectedModified: expectedModified,
        sourceSha256: sourceSha, confirmationScope: confirmationScope)
    } catch {
      throw Failure.coded(code: "file_receipt_pending", message: "文件可能已写入，但回执落盘失败，需按原动作 ID 核对。")
    }
  }

  static func reconcile(root: URL, operation: String, sourcePath: String, directory: String?,
                        expectedSize: Int64, expectedModified: Int64,
                        actionId: String, expectedSha256: String? = nil,
                        confirmationScope: String? = nil) throws -> [String: Any] {
    let expectedSha = expectedSha256?.lowercased()
    if let existing = loadReceipt(root: root, actionId: actionId) {
      let matches = receiptMatchesRequest(
        existing, root: root, operation: operation, sourcePath: sourcePath,
        directory: directory, expectedSize: expectedSize, expectedModified: expectedModified,
        expectedSha256: expectedSha, confirmationScope: confirmationScope)
      if matches, receiptOnDisk(existing, root: root) {
        var out = resultMapWithSha(existing, deduplicated: true)
        out["state"] = "completed"
        out["verified"] = true
        return out
      }
      return ["state": "unverified", "verified": false, "actionId": actionId,
              "reason": matches ? "ledger_state_changed" : "action_binding_mismatch"]
    }

    let sourceVersion = fileVersion(sourcePath)
    let sourceUnchanged = sourceVersion?.size == expectedSize && sourceVersion?.modified == expectedModified &&
      (expectedSha == nil || expectedSha?.isEmpty == true || sha256OfFile(sourcePath) == expectedSha)
    let basicCandidates = postConditionCandidates(root: root, operation: operation, sourcePath: sourcePath,
                                                  directory: directory, expectedSize: expectedSize,
                                                  expectedModified: expectedModified)
    if let intent = loadIntent(root: root, actionId: actionId) {
      guard intentMatchesRequest(
        intent, root: root, operation: operation, sourcePath: sourcePath,
        directory: directory, expectedSize: expectedSize, expectedModified: expectedModified,
        expectedSha256: expectedSha, confirmationScope: confirmationScope) else {
        return ["state": "unverified", "verified": false, "actionId": actionId, "reason": "action_binding_mismatch"]
      }
      guard let sourceSha = intent["sourceSha256"] as? String else {
        return ["state": "unverified", "verified": false, "actionId": actionId, "reason": "intent_invalid"]
      }
      if sourceVersion != nil && sha256OfFile(sourcePath) != sourceSha {
        return ["state": "unverified", "verified": false, "actionId": actionId, "reason": "source_content_changed"]
      }
      if let published = intent["publishedPath"] as? String, !published.isEmpty {
        if publishedTargetAllowed(published, root: root, operation: operation, directory: directory),
           targetMatches(published, sha: sourceSha, size: expectedSize, modified: expectedModified, operation: operation),
           (operation == "copy" ? sourceVersion != nil : !pathExists(sourcePath)) {
          return try recoveredCompletion(root: root, actionId: actionId, operation: operation,
                                         sourcePath: sourcePath, targetPath: published, sourceSha: sourceSha,
                                         directory: directory, expectedSize: expectedSize,
                                         expectedModified: expectedModified, confirmationScope: confirmationScope)
        }
        return ["state": "unverified", "verified": false, "actionId": actionId, "reason": "published_target_changed"]
      }
      let shaCandidates = basicCandidates.filter { sha256OfFile($0) == sourceSha }
      if operation != "copy", sourceVersion != nil, shaCandidates.isEmpty,
         sourceUnchangedForIntent(sourceVersion, expectedSize, expectedModified, sourcePath, sourceSha) {
        return ["state": "not_executed", "verified": true, "actionId": actionId, "reason": "source_unchanged_with_intent"]
      }
      // A prepared-only intent without a committed write record never proves ownership
      // of a pre-existing destination file, even if bytes match exactly.
      return ["state": "unverified", "verified": false, "actionId": actionId, "reason": "no_committed_write_record"]
    }

    if operation != "copy", sourceUnchanged, basicCandidates.isEmpty {
      return ["state": "not_executed", "verified": true, "actionId": actionId, "reason": "source_unchanged"]
    }
    // Without a pre-execution intent credential, candidates never prove action ownership.
    return ["state": "unverified", "verified": false, "actionId": actionId, "reason": "missing_action_credential"]
  }

  private static func sourceUnchangedForIntent(_ ver: (size: Int64, modified: Int64)?, _ expectedSize: Int64,
                                               _ expectedModified: Int64, _ path: String, _ sha: String) -> Bool {
    guard let ver, ver.size == expectedSize, ver.modified == expectedModified else { return false }
    return sha256OfFile(path) == sha
  }

  private static func publishedTargetAllowed(_ path: String, root: URL, operation: String, directory: String?) -> Bool {
    guard insideRoot(path, root: root) else { return false }
    if operation == "trash" { return canonPath(path).contains("/.moze-trash/") }
    if operation == "restore" { return !canonPath(path).contains("/.moze-trash/") }
    guard let directory else { return false }
    return canonPath((path as NSString).deletingLastPathComponent) == canonPath(directory)
  }

  private static func targetMatches(_ path: String, sha: String, size: Int64, modified: Int64, operation: String) -> Bool {
    guard let v = fileVersion(path), v.size == size else { return false }
    if operation != "copy" && v.modified != modified { return false }
    return sha256OfFile(path) == sha
  }

  private static func recoveredCompletion(root: URL, actionId: String, operation: String,
                                          sourcePath: String, targetPath: String, sourceSha: String,
                                          directory: String?, expectedSize: Int64,
                                          expectedModified: Int64, confirmationScope: String?) throws -> [String: Any] {
    let name = (targetPath as NSString).lastPathComponent
    _ = try recordCommitted(
      root: root, actionId: actionId, operation: operation, sourcePath: sourcePath,
      resultPath: targetPath, name: name, deduplicated: true, directory: directory,
      expectedSize: expectedSize, expectedModified: expectedModified,
      sourceSha256: sourceSha, confirmationScope: confirmationScope)
    var out = resultMapWithSha(loadReceipt(root: root, actionId: actionId) ?? [:], deduplicated: true)
    out["path"] = targetPath
    out["name"] = name
    out["state"] = "completed"
    out["verified"] = true
    out["recoveredWithoutReceipt"] = true
    out["credentialSource"] = "intent"
    return out
  }

  private static func postConditionCandidates(root: URL, operation: String, sourcePath: String,
                                              directory: String?, expectedSize: Int64,
                                              expectedModified: Int64) -> [String] {
    if operation == "copy" || expectedSize < 0 { return [] }
    let sourceURL = URL(fileURLWithPath: sourcePath)
    let name = sourceURL.lastPathComponent
    let ext = sourceURL.pathExtension
    let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
    let pattern = try? NSRegularExpression(pattern: "^\(NSRegularExpression.escapedPattern(for: stem)) \\([0-9]+\\)" +
      (ext.isEmpty ? "" : NSRegularExpression.escapedPattern(for: ".\(ext)")) + "$")
    func matchesName(_ candidate: String) -> Bool {
      if candidate == name { return true }
      guard let pattern else { return false }
      return pattern.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)) != nil
    }
    var out: [String] = []
    let fm = FileManager.default
    if operation == "trash" {
      let trashPath = root.path + "/.moze-trash"
      guard let buckets = try? fm.contentsOfDirectory(atPath: trashPath) else { return [] }
      func scan(_ dirPath: String, depth: Int) {
        guard depth >= 0, out.count < 64,
              let names = try? fm.contentsOfDirectory(atPath: dirPath) else { return }
        for leaf in names where !leaf.hasPrefix(".") {
          let childPath = dirPath + "/" + leaf
          var info = stat()
          guard Darwin.lstat(childPath, &info) == 0 else { continue }
          if (info.st_mode & S_IFMT) == S_IFDIR, depth > 0 {
            scan(childPath, depth: depth - 1)
          } else if (info.st_mode & S_IFMT) == S_IFREG, matchesName(leaf),
                    let v = fileVersion(childPath), v.size == expectedSize, v.modified == expectedModified {
            out.append(childPath)
          }
        }
      }
      for namePart in buckets where UUID(uuidString: namePart) != nil {
        scan(trashPath + "/" + namePart, depth: 3)
      }
    } else if let directory, insideRoot(directory, root: root),
              let children = try? fm.contentsOfDirectory(atPath: directory) {
      for childName in children where matchesName(childName) {
        let candidate = (directory as NSString).appendingPathComponent(childName)
        if let v = fileVersion(candidate), v.size == expectedSize, v.modified == expectedModified {
          out.append(candidate)
        }
      }
    }
    return out
  }
}
