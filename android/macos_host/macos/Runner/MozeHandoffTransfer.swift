import Foundation
import CryptoKit

/// Persistent receipt and disk identity store for phone -> Mac uploads.
/// Metadata only: no absolute paths, file content, handles or credentials.
/// Verification is read-only; writes happen atomically before/after upload
/// side effects so an interrupted finish can still be verified after restart.
final class MozeHandoffReceiptStore {
  struct Receipt {
    var uploadId: String
    var transferId: String?
    var requestedName: String
    var savedName: String?
    var size: Int64?
    var sha256: String?
    var state: String
    var expectedSize: Int64?
    var expectedSha256: String?
    var createdAt: Int64
    var updatedAt: Int64
    var verifiedAt: Int64?
  }

  struct Resolution {
    let status: String
    let name: String?
    let size: Int64?
    let sha256: String?
    let fileURL: URL?
    let uploadId: String?
    let transferId: String?
    let verifiedAt: Int64?
    let detail: String?
  }

  static let maxPhoneToMacBytes: Int64 = 1024 * 1024 * 1024
  static let maxReceipts = 64
  private static let transferPattern = try! NSRegularExpression(pattern: "^tx_[0-9a-f]{16,40}$")
  private static let uploadPattern = try! NSRegularExpression(pattern: "^[A-Za-z0-9_-]{1,128}$")
  private static let shaPattern = try! NSRegularExpression(pattern: "^[a-f0-9]{64}$")
  private static let unsafePattern = try! NSRegularExpression(pattern: "[\u{0000}-\u{001f}\u{007f}-\u{009f}\u{202a}-\u{202e}\u{2066}-\u{2069}]")

  static var defaultDownloadsDirectory: URL {
    MozeInstanceScope.downloadsDirectory()
  }

  private let fileURL: URL
  private let downloadsDirectory: URL
  private let clock: () -> Int64
  private let lock = NSLock()
  private var receipts: [String: Receipt] = [:]
  private var byTransfer: [String: String] = [:]
  private var loaded = false

  init(
    fileURL: URL,
    downloadsDirectory: URL = MozeHandoffReceiptStore.defaultDownloadsDirectory,
    clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.fileURL = fileURL
    self.downloadsDirectory = downloadsDirectory
    self.clock = clock
  }

  static func validTransferId(_ value: String?) -> Bool {
    guard let value else { return false }
    return transferPattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
  }

  static func validUploadId(_ value: String?) -> Bool {
    guard let value else { return false }
    return uploadPattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
  }

  static func validSha256(_ value: String?) -> Bool {
    guard let value else { return false }
    return shaPattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
  }

  static func safeName(_ value: String?) -> Bool {
    guard let value, !value.isEmpty, value == value.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.hasPrefix("."), value.utf8.count <= 220,
          !value.contains("/"), !value.contains("\\"), !value.contains(":") else { return false }
    return unsafePattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) == nil
  }

  static func savedNameMatches(requested: String, saved: String?) -> Bool {
    guard let saved else { return false }
    if saved == requested { return true }
    let chars = Array(requested)
    let dot = chars.lastIndex(of: ".") ?? 0
    let split = dot > 0 ? dot : chars.count
    let stem = String(chars[0..<split])
    let ext = String(chars[split...])
    guard saved.hasPrefix(stem), saved.hasSuffix(ext), saved.count > requested.count else { return false }
    let end = saved.index(saved.endIndex, offsetBy: -ext.count)
    let start = saved.index(saved.startIndex, offsetBy: stem.count)
    let number = String(saved[start..<end])
    return number.range(of: "^ \\([1-9][0-9]{0,2}\\)$", options: .regularExpression) != nil
  }

  private static func lstatMode(_ url: URL) -> mode_t? {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return nil }
    return info.st_mode & S_IFMT
  }

  static func isRegularNonSymlink(_ url: URL) -> Bool {
    guard let mode = lstatMode(url) else { return false }
    return mode == S_IFREG
  }

  static func isPlainDirectory(_ url: URL) -> Bool {
    guard let mode = lstatMode(url) else { return false }
    return mode == S_IFDIR
  }

  static func fileSize(_ url: URL) -> Int64? {
    var info = stat()
    guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    return Int64(info.st_size)
  }

  static func sha256File(_ url: URL, expectedSize: Int64? = nil) -> String? {
    guard isRegularNonSymlink(url), let size = fileSize(url) else { return nil }
    if let expectedSize, expectedSize != size { return nil }
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    var total: Int64 = 0
    while true {
      let chunk: Data?
      do { chunk = try handle.read(upToCount: 64 * 1024) } catch { return nil }
      guard let chunk, !chunk.isEmpty else { break }
      total += Int64(chunk.count)
      if let expectedSize, total > expectedSize { return nil }
      hasher.update(data: chunk)
    }
    if let expectedSize, total != expectedSize { return nil }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private static func sha256FileForSize(_ url: URL, size: Int64) -> String? {
    guard let actual = fileSize(url), actual == size else { return nil }
    return sha256File(url, expectedSize: size)
  }

  private func loadIfNeeded() {
    if loaded { return }
    loaded = true
    receipts.removeAll()
    byTransfer.removeAll()
    let fm = FileManager.default
    guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
          attrs[.type] as? FileAttributeType == .typeRegular,
          let data = try? Data(contentsOf: fileURL),
          data.count > 0, data.count <= 1024 * 1024,
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          root["v"] as? Int == 1,
          let rows = root["receipts"] as? [[String: Any]] else { return }
    for row in rows.prefix(MozeHandoffReceiptStore.maxReceipts * 2) {
      guard let parsed = parseReceipt(row) else { continue }
      receipts[parsed.uploadId] = parsed
    }
    for receipt in receipts.values where receipt.transferId != nil && receipt.state == "attempt" {
      byTransfer[receipt.transferId!] = receipt.uploadId
    }
    for receipt in receipts.values where receipt.state == "saved" {
      if let tx = receipt.transferId { byTransfer[tx] = receipt.uploadId }
    }
  }

  private func parseReceipt(_ row: [String: Any]) -> Receipt? {
    guard let uploadId = row["uploadId"] as? String, MozeHandoffReceiptStore.validUploadId(uploadId),
          let requestedName = row["requestedName"] as? String, MozeHandoffReceiptStore.safeName(requestedName),
          let state = row["state"] as? String, state == "attempt" || state == "saved",
          let createdAt = int64(row["createdAt"]), createdAt > 0,
          let updatedAt = int64(row["updatedAt"]), updatedAt > 0 else { return nil }
    let transferId = row["transferId"] as? String
    if let transferId, !MozeHandoffReceiptStore.validTransferId(transferId) { return nil }
    let savedName = row["savedName"] as? String
    if let savedName {
      guard MozeHandoffReceiptStore.safeName(savedName),
            MozeHandoffReceiptStore.savedNameMatches(requested: requestedName, saved: savedName) else { return nil }
    }
    let size = int64(row["size"])
    if let size, size < 0 || size > MozeHandoffReceiptStore.maxPhoneToMacBytes { return nil }
    let sha256 = row["sha256"] as? String
    if let sha256, !MozeHandoffReceiptStore.validSha256(sha256) { return nil }
    let expectedSize = int64(row["expectedSize"])
    if let expectedSize, expectedSize < 0 || expectedSize > MozeHandoffReceiptStore.maxPhoneToMacBytes { return nil }
    let expectedSha = row["expectedSha256"] as? String
    if let expectedSha, !MozeHandoffReceiptStore.validSha256(expectedSha) { return nil }
    let verifiedAt = int64(row["verifiedAt"])
    if state == "saved" && (savedName == nil || size == nil || sha256 == nil) { return nil }
    return Receipt(uploadId: uploadId, transferId: transferId, requestedName: requestedName,
                   savedName: savedName, size: size, sha256: sha256, state: state,
                   expectedSize: expectedSize, expectedSha256: expectedSha,
                   createdAt: createdAt, updatedAt: updatedAt, verifiedAt: verifiedAt)
  }

  private func int64(_ value: Any?) -> Int64? {
    if let number = value as? NSNumber { return number.int64Value }
    if let value = value as? Int64 { return value }
    return nil
  }

  private func serialized() -> Data? {
    var rows: [[String: Any]] = []
    for receipt in receipts.values {
      var row: [String: Any] = [
        "uploadId": receipt.uploadId,
        "requestedName": receipt.requestedName,
        "state": receipt.state,
        "createdAt": receipt.createdAt,
        "updatedAt": receipt.updatedAt,
      ]
      if let value = receipt.transferId { row["transferId"] = value }
      if let value = receipt.savedName { row["savedName"] = value }
      if let value = receipt.size { row["size"] = value }
      if let value = receipt.sha256 { row["sha256"] = value }
      if let value = receipt.expectedSize { row["expectedSize"] = value }
      if let value = receipt.expectedSha256 { row["expectedSha256"] = value }
      if let value = receipt.verifiedAt { row["verifiedAt"] = value }
      rows.append(row)
    }
    return try? JSONSerialization.data(withJSONObject: ["v": 1, "receipts": rows], options: [])
  }

  private func persist() -> Bool {
    guard let data = serialized() else { return false }
    let fm = FileManager.default
    let parent = fileURL.deletingLastPathComponent()
    do {
      try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch {
      return false
    }
    guard MozeHandoffReceiptStore.isPlainDirectory(parent) else { return false }
    do {
      try data.write(to: fileURL, options: [.atomic])
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
      return true
    } catch {
      return false
    }
  }

  private func pruneLocked() {
    if receipts.count <= MozeHandoffReceiptStore.maxReceipts { return }
    let ordered = receipts.values.sorted { $0.updatedAt < $1.updatedAt }
    for receipt in ordered.prefix(receipts.count - MozeHandoffReceiptStore.maxReceipts) {
      receipts.removeValue(forKey: receipt.uploadId)
    }
    rebuildTransferIndexLocked()
  }

  private func rebuildTransferIndexLocked() {
    byTransfer.removeAll()
    for receipt in receipts.values where receipt.state == "attempt" {
      if let tx = receipt.transferId { byTransfer[tx] = receipt.uploadId }
    }
    for receipt in receipts.values where receipt.state == "saved" {
      if let tx = receipt.transferId { byTransfer[tx] = receipt.uploadId }
    }
  }

  /// Persists tx -> uploadId as soon as the receiver creates a transfer.
  @discardableResult
  func rememberAttempt(uploadId: String, transferId: String?, name: String) -> Bool {
    guard MozeHandoffReceiptStore.validUploadId(uploadId),
          MozeHandoffReceiptStore.safeName(name),
          transferId == nil || MozeHandoffReceiptStore.validTransferId(transferId) else { return false }
    lock.lock()
    defer { lock.unlock() }
    loadIfNeeded()
    let now = clock()
    if let tx = transferId, let previousId = byTransfer[tx], previousId != uploadId,
       let previous = receipts[previousId], previous.state == "attempt" {
      receipts.removeValue(forKey: previousId)
    }
    if var existing = receipts[uploadId] {
      if existing.state == "saved" { return existing.transferId == transferId }
      existing.transferId = transferId ?? existing.transferId
      existing.requestedName = name
      existing.updatedAt = now
      receipts[uploadId] = existing
    } else {
      receipts[uploadId] = Receipt(
        uploadId: uploadId, transferId: transferId, requestedName: name,
        savedName: nil, size: nil, sha256: nil, state: "attempt",
        expectedSize: nil, expectedSha256: nil,
        createdAt: now, updatedAt: now, verifiedAt: nil)
    }
    if let tx = transferId { byTransfer[tx] = uploadId }
    pruneLocked()
    return persist()
  }

  /// Persists the expected finish digest/size before the receiver publishes.
  @discardableResult
  func rememberExpectation(uploadId: String, size: Int64?, sha256: String?) -> Bool {
    guard MozeHandoffReceiptStore.validUploadId(uploadId),
          size == nil || (size! >= 0 && size! <= MozeHandoffReceiptStore.maxPhoneToMacBytes),
          sha256 == nil || MozeHandoffReceiptStore.validSha256(sha256) else { return false }
    lock.lock()
    defer { lock.unlock() }
    loadIfNeeded()
    guard var existing = receipts[uploadId], existing.state == "attempt" else { return false }
    existing.expectedSize = size
    existing.expectedSha256 = sha256
    existing.updatedAt = clock()
    receipts[uploadId] = existing
    return persist()
  }

  @discardableResult
  func rememberReceipt(
    uploadId: String, transferId: String?, requestedName: String?,
    savedName: String, size: Int64, sha256: String
  ) -> Bool {
    guard MozeHandoffReceiptStore.validUploadId(uploadId),
          MozeHandoffReceiptStore.safeName(savedName),
          size >= 0, size <= MozeHandoffReceiptStore.maxPhoneToMacBytes,
          MozeHandoffReceiptStore.validSha256(sha256),
          transferId == nil || MozeHandoffReceiptStore.validTransferId(transferId) else { return false }
    lock.lock()
    defer { lock.unlock() }
    loadIfNeeded()
    let existing = receipts[uploadId]
    let tx = transferId ?? existing?.transferId
    let requested = requestedName ?? existing?.requestedName ?? savedName
    guard MozeHandoffReceiptStore.safeName(requested),
          MozeHandoffReceiptStore.savedNameMatches(requested: requested, saved: savedName) else { return false }
    let now = clock()
    if let tx, let previousId = byTransfer[tx], previousId != uploadId,
       let previous = receipts[previousId], previous.state == "attempt" {
      receipts.removeValue(forKey: previousId)
    }
    var receipt = existing ?? Receipt(
      uploadId: uploadId, transferId: tx, requestedName: requested,
      savedName: nil, size: nil, sha256: nil, state: "attempt",
      expectedSize: nil, expectedSha256: nil, createdAt: now, updatedAt: now, verifiedAt: nil)
    receipt.transferId = tx
    receipt.requestedName = requested
    receipt.savedName = savedName
    receipt.size = size
    receipt.sha256 = sha256
    receipt.state = "saved"
    receipt.updatedAt = now
    receipt.verifiedAt = now
    receipts[uploadId] = receipt
    if let tx { byTransfer[tx] = uploadId }
    pruneLocked()
    return persist()
  }

  func requestedName(forUploadId uploadId: String) -> String? {
    lock.lock()
    defer { lock.unlock() }
    loadIfNeeded()
    return receipts[uploadId]?.requestedName
  }

  func transferId(forUploadId uploadId: String) -> String? {
    lock.lock()
    defer { lock.unlock() }
    loadIfNeeded()
    return receipts[uploadId]?.transferId
  }

  func receipt(transferId: String) -> Receipt? {
    lock.lock()
    defer { lock.unlock() }
    loadIfNeeded()
    guard let uploadId = byTransfer[transferId] else { return nil }
    return receipts[uploadId]
  }

  func lookup(uploadId: String?, transferId: String?) -> Receipt? {
    lock.lock()
    defer { lock.unlock() }
    loadIfNeeded()
    if let uploadId, let receipt = receipts[uploadId] { return receipt }
    if let transferId, let mapped = byTransfer[transferId] { return receipts[mapped] }
    return nil
  }

  private func diskDirectory() -> URL? {
    let dir = downloadsDirectory.standardizedFileURL
    guard MozeHandoffReceiptStore.isPlainDirectory(dir) else { return nil }
    return dir
  }

  private func scanForDigest(directory: URL, size: Int64, sha256: String, excluding: String? = nil) -> [String] {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
    var matches: [String] = []
    for raw in names.sorted().prefix(200) {
      if raw.hasPrefix(".") || raw == excluding {
        continue
      }
      let url = directory.appendingPathComponent(raw)
      guard MozeHandoffReceiptStore.isRegularNonSymlink(url),
            MozeHandoffReceiptStore.fileSize(url) == size else { continue }
      guard let actual = MozeHandoffReceiptStore.sha256File(url, expectedSize: size) else { continue }
      guard actual == sha256 else { continue }
      matches.append(raw)
      if matches.count > 1 { break }
    }
    return matches
  }

  private func verifyDisk(receipt: Receipt) -> Resolution {
    guard let savedName = receipt.savedName, MozeHandoffReceiptStore.safeName(savedName),
          let size = receipt.size, let sha256 = receipt.sha256,
          MozeHandoffReceiptStore.validSha256(sha256) else {
      return Resolution(status: "unable_to_verify", name: nil, size: nil, sha256: nil,
                        fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                        verifiedAt: nil, detail: "invalid_receipt")
    }
    guard let dir = diskDirectory() else {
      return Resolution(status: "missing", name: savedName, size: size, sha256: sha256,
                        fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                        verifiedAt: nil, detail: "directory_unavailable")
    }
    let target = dir.appendingPathComponent(savedName).standardizedFileURL
    guard target.deletingLastPathComponent().standardizedFileURL == dir else {
      return Resolution(status: "replaced", name: savedName, size: size, sha256: sha256,
                        fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                        verifiedAt: nil, detail: "outside_directory")
    }
    var info = stat()
    if lstat(target.path, &info) != 0 {
      let candidates = scanForDigest(directory: dir, size: size, sha256: sha256)
      if candidates.count == 1 {
        return Resolution(status: "moved", name: candidates[0], size: size, sha256: sha256,
                          fileURL: dir.appendingPathComponent(candidates[0]), uploadId: receipt.uploadId,
                          transferId: receipt.transferId, verifiedAt: nil, detail: "moved")
      }
      if candidates.count > 1 {
        return Resolution(status: "ambiguous", name: nil, size: size, sha256: sha256,
                          fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                          verifiedAt: nil, detail: "ambiguous")
      }
      return Resolution(status: "missing", name: savedName, size: size, sha256: sha256,
                        fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                        verifiedAt: nil, detail: "missing")
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
      return Resolution(status: "replaced", name: savedName, size: size, sha256: sha256,
                        fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                        verifiedAt: nil, detail: "not_regular")
    }
    guard Int64(info.st_size) == size else {
      return Resolution(status: "replaced", name: savedName, size: size, sha256: sha256,
                        fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                        verifiedAt: nil, detail: "size_changed")
    }
    guard let actual = MozeHandoffReceiptStore.sha256File(target, expectedSize: size), actual == sha256 else {
      return Resolution(status: "replaced", name: savedName, size: size, sha256: sha256,
                        fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                        verifiedAt: nil, detail: "digest_changed")
    }
    return Resolution(status: "found", name: savedName, size: size, sha256: sha256,
                      fileURL: target, uploadId: receipt.uploadId, transferId: receipt.transferId,
                      verifiedAt: clock(), detail: nil)
  }

  /// Read-only verification against persisted receipt + actual file bytes.
  func resolve(
    uploadId: String?,
    transferId: String?,
    activeUploads: Set<String> = [],
    expectedName: String? = nil,
    expectedSize: Int64? = nil,
    expectedSha: String? = nil,
    expectedRequestedName: String? = nil
  ) -> Resolution {
    let expectedSizeArg = expectedSize
    let expectedShaArg = expectedSha
    if let uploadId, !MozeHandoffReceiptStore.validUploadId(uploadId) {
      return Resolution(status: "unable_to_verify", name: nil, size: nil, sha256: nil, fileURL: nil,
                        uploadId: nil, transferId: transferId, verifiedAt: nil, detail: "invalid_id")
    }
    if let transferId, !MozeHandoffReceiptStore.validTransferId(transferId) {
      return Resolution(status: "unable_to_verify", name: nil, size: nil, sha256: nil, fileURL: nil,
                        uploadId: uploadId, transferId: nil, verifiedAt: nil, detail: "invalid_id")
    }
    if uploadId == nil && transferId == nil {
      return Resolution(status: "unable_to_verify", name: nil, size: nil, sha256: nil, fileURL: nil,
                        uploadId: nil, transferId: nil, verifiedAt: nil, detail: "missing_id")
    }
    lock.lock()
    loadIfNeeded()
    let uploadReceipt = uploadId.flatMap { receipts[$0] }
    let transferReceipt = transferId.flatMap { byTransfer[$0] }.flatMap { receipts[$0] }
    let receipt: Receipt?
    if let uploadReceipt, let transferReceipt, uploadReceipt.uploadId != transferReceipt.uploadId {
      lock.unlock()
      return Resolution(status: "unable_to_verify", name: nil, size: nil, sha256: nil, fileURL: nil,
                        uploadId: uploadId, transferId: transferId, verifiedAt: nil, detail: "conflict")
    } else {
      receipt = uploadReceipt ?? transferReceipt
    }
    lock.unlock()
    guard let receipt else {
      if uploadId == nil && transferId != nil {
        return Resolution(status: "not_found", name: nil, size: nil, sha256: nil, fileURL: nil,
                          uploadId: nil, transferId: transferId, verifiedAt: nil, detail: "no_attempt")
      }
      return Resolution(status: "unable_to_verify", name: nil, size: nil, sha256: nil, fileURL: nil,
                        uploadId: uploadId, transferId: transferId, verifiedAt: nil, detail: "no_receipt")
    }
    if let expectedRequestedName, expectedRequestedName != receipt.requestedName {
      return Resolution(status: "replaced", name: receipt.savedName, size: receipt.size, sha256: receipt.sha256,
                        fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                        verifiedAt: nil, detail: "request_changed")
    }
    if receipt.state == "attempt" {
      let age = clock() - receipt.updatedAt
      if activeUploads.contains(receipt.uploadId) && age >= 0 && age <= 125_000 {
        return Resolution(status: "processing", name: nil, size: nil, sha256: nil, fileURL: nil,
                          uploadId: receipt.uploadId, transferId: receipt.transferId, verifiedAt: nil, detail: "processing")
      }
      // Crash after the receiver published but before the receipt row was
      // written: prove the file by exact expected digest + size + name shape.
      if let dir = diskDirectory(), let plannedSize = receipt.expectedSize,
         let plannedSha = receipt.expectedSha256 {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path))?.sorted() ?? []
        var matches: [String] = []
        for raw in names.prefix(200) {
          guard MozeHandoffReceiptStore.savedNameMatches(requested: receipt.requestedName, saved: raw) else { continue }
          let url = dir.appendingPathComponent(raw)
          guard MozeHandoffReceiptStore.fileSize(url) == plannedSize,
                let actual = MozeHandoffReceiptStore.sha256File(url, expectedSize: plannedSize),
                actual == plannedSha else { continue }
          matches.append(raw)
          if matches.count > 1 { break }
        }
        if matches.count == 1 {
          let name = matches[0]
          let url = dir.appendingPathComponent(name)
          if let expectedName, expectedName != name {
            return Resolution(status: "replaced", name: name, size: plannedSize, sha256: plannedSha, fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId, verifiedAt: nil, detail: "name_changed")
          }
          if let expectedSizeArg, expectedSizeArg != plannedSize {
            return Resolution(status: "replaced", name: name, size: plannedSize, sha256: plannedSha, fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId, verifiedAt: nil, detail: "size_changed")
          }
          if let expectedShaArg, expectedShaArg.lowercased() != plannedSha {
            return Resolution(status: "replaced", name: name, size: plannedSize, sha256: plannedSha, fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId, verifiedAt: nil, detail: "digest_changed")
          }
          return Resolution(status: "found", name: name, size: plannedSize, sha256: plannedSha,
                            fileURL: url, uploadId: receipt.uploadId, transferId: receipt.transferId,
                            verifiedAt: clock(), detail: "recovered_attempt")
        }
        if matches.count > 1 {
          return Resolution(status: "ambiguous", name: nil, size: plannedSize, sha256: plannedSha,
                            fileURL: nil, uploadId: receipt.uploadId, transferId: receipt.transferId,
                            verifiedAt: nil, detail: "ambiguous")
        }
      }
      return Resolution(status: "not_found", name: nil, size: nil, sha256: nil, fileURL: nil,
                        uploadId: receipt.uploadId, transferId: receipt.transferId, verifiedAt: nil, detail: "not_finished")
    }
    let resolution = verifyDisk(receipt: receipt)
    if resolution.status != "found" { return resolution }
    guard let name = resolution.name, let size = resolution.size, let sha = resolution.sha256 else { return resolution }
    if let expectedName, expectedName != name {
      return Resolution(status: "replaced", name: name, size: size, sha256: sha, fileURL: nil,
                        uploadId: receipt.uploadId, transferId: receipt.transferId, verifiedAt: nil, detail: "name_changed")
    }
    if let expectedSizeArg, expectedSizeArg != size {
      return Resolution(status: "replaced", name: name, size: size, sha256: sha, fileURL: nil,
                        uploadId: receipt.uploadId, transferId: receipt.transferId, verifiedAt: nil, detail: "size_changed")
    }
    if let expectedShaArg, !expectedShaArg.lowercased().isEmpty {
      if !MozeHandoffReceiptStore.validSha256(expectedShaArg.lowercased()) || expectedShaArg.lowercased() != sha {
        return Resolution(status: "replaced", name: name, size: size, sha256: sha, fileURL: nil,
                          uploadId: receipt.uploadId, transferId: receipt.transferId, verifiedAt: nil, detail: "digest_changed")
      }
    }
    return resolution
  }

  /// Maps a Resolution to the read-only verify response fields.
  func verifyStatus(_ resolution: Resolution) -> String {
    switch resolution.status {
    case "found": return "found"
    case "processing": return "processing"
    case "not_found", "missing", "moved", "replaced": return "not_found"
    case "unable_to_verify", "ambiguous": return "unable_to_verify"
    default: return "failed"
    }
  }
}
