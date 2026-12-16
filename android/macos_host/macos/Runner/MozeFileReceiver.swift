import Foundation
import CryptoKit
import Darwin

final class MozeFileReceiver {
  private final class Transfer {
    let url: URL
    let name: String
    let handle: FileHandle
    var size = 0
    var hash = SHA256()
    var touched = Date()
    init(directory: URL, name: String) throws {
      self.name = name
      url = directory.appendingPathComponent(".moze-\(UUID().uuidString).part")
      let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      guard fd >= 0 else { throw Failure("无法写入 Mac 下载目录，请检查文件权限和可用空间。") }
      handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    deinit {
      try? handle.close()
      try? FileManager.default.removeItem(at: url)
    }
  }

  struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }

  private let lock = NSLock()
  private let directory: URL
  private var transfers: [UUID: Transfer] = [:]

  init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Downloads/Moze", isDirectory: true)) {
    self.directory = directory
  }

  private func expire(_ id: UUID) {
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 120) { [weak self] in
      guard let self else { return }
      self.lock.lock()
      defer { self.lock.unlock() }
      guard let item = self.transfers[id] else { return }
      if Date().timeIntervalSince(item.touched) >= 119 {
        self.transfers.removeValue(forKey: id)
      } else {
        self.expire(id)
      }
    }
  }

  func receive(_ data: Data) throws -> [String: Any] {
    guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let action = body["action"] as? String else { throw Failure("传输请求无效。") }
    lock.lock()
    defer { lock.unlock() }
    if action == "begin" {
      guard transfers.count < 4 else { throw Failure("传输任务过多，请稍后再试。") }
      guard let raw = body["name"] as? String else { throw Failure("缺少文件名。") }
      let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, name.utf8.count <= 230, !name.hasPrefix("."),
            !name.contains("/"), !name.contains("\\"), !name.contains(":"),
            name.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure("请修改文件名后重试。") }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
      else { throw Failure("下载目录不能是符号链接。") }
      let id = UUID()
      transfers[id] = try Transfer(directory: directory, name: name)
      expire(id)
      return ["ok": true, "id": id.uuidString]
    }
    guard let raw = body["id"] as? String, let id = UUID(uuidString: raw),
          let item = transfers[id] else { throw Failure("传输已过期，请重新选择文件。") }
    if action == "cancel" {
      transfers.removeValue(forKey: id)
      return ["ok": true]
    }
    guard let offset = body["offset"] as? Int, offset == item.size else {
      throw Failure("文件分块顺序错误。")
    }
    if action == "append" {
      guard let encoded = body["bytes"] as? String,
            let bytes = Data(base64Encoded: encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")),
            !bytes.isEmpty, bytes.count <= 256 * 1024, item.size + bytes.count <= 1024 * 1024 * 1024
      else { throw Failure("传输分块无效或文件超过 1 GB。") }
      do { try item.handle.write(contentsOf: bytes) }
      catch { transfers.removeValue(forKey: id); throw error }
      item.hash.update(data: bytes)
      item.size += bytes.count
      item.touched = Date()
      return ["ok": true, "offset": item.size]
    }
    guard action == "finish" else { throw Failure("未知的传输请求。") }
    defer { transfers.removeValue(forKey: id) }
    let digest = item.hash.finalize().map { String(format: "%02x", $0) }.joined()
    guard body["sha256"] as? String == digest else { throw Failure("文件校验失败，未保存。") }
    try item.handle.synchronize()
    try item.handle.close()
    let path = item.name as NSString
    let ext = path.pathExtension
    let suffix = ext.isEmpty ? "" : ".\(ext)"
    for index in 0..<1000 {
      let name = index == 0 ? item.name : "\(path.deletingPathExtension) (\(index))\(suffix)"
      let target = directory.appendingPathComponent(name)
      if link(item.url.path, target.path) == 0 {
        return ["ok": true, "name": name, "size": item.size, "sha256": digest]
      }
      if errno != EEXIST { throw Failure("无法在下载目录中保存文件。") }
    }
    throw Failure("同名文件过多，请换个文件名。")
  }
}
