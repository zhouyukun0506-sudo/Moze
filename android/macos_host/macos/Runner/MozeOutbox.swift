import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Offline metadata lives only in the app's private, excluded-from-backup
/// directory. The per-install key never travels over Flutter's method channel.
/// The binding (the exact device, grant, bot and thread) is authenticated.
enum MozeOutbox {
  private enum Failure: Error { case scope, storage, changed }
  private static let lock = NSLock()
  private static let limit = 262144

  private static func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  static func identity(_ scope: [String: Any]) throws -> String {
    guard Set(scope.keys) == Set(["deviceId", "botId", "threadId", "grantId"]),
      let grant = scope["grantId"] as? String, grant.utf8.count == 36,
      grant.range(of: "^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$",
                  options: .regularExpression) != nil else { throw Failure.scope }
    var parts = ["relay-501", grant]
    for k in ["deviceId", "botId", "threadId"] {
      guard let value = scope[k] as? String,
        (1...128).contains(value.utf8.count),
        value.utf8.allSatisfy({ $0 == 45 || $0 == 95 || (48...57).contains($0)
          || (65...90).contains($0) || (97...122).contains($0) }) else { throw Failure.scope }
      parts.append(value)
    }
    return hex(Data(parts.joined(separator: ":").utf8))
  }

  private static func key(create: Bool) throws -> SymmetricKey {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "app.moze.macos.relay-outbox-v1",
      kSecAttrAccount as String: "private-delivery-key",
      kSecAttrSynchronizable as String: false
    ]
    var read = query
    read[kSecMatchLimit as String] = kSecMatchLimitOne
    read[kSecReturnData as String] = true
    let auth = LAContext()
    auth.interactionNotAllowed = true
    read[kSecUseAuthenticationContext as String] = auth
    var data: CFTypeRef?
    let status = SecItemCopyMatching(read as CFDictionary, &data)
    if status == errSecSuccess, let raw = data as? Data, raw.count == 32 {
      return SymmetricKey(data: raw)
    }
    // Never replace a key after access errors or a failed decryption.
    guard create, status == errSecItemNotFound else { throw Failure.storage }
    let fresh = SymmetricKey(size: .bits256)
    var add = query
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    add[kSecValueData as String] = fresh.withUnsafeBytes { Data($0) }
    guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw Failure.storage }
    return fresh
  }

  private static func isolatedKey(directory: URL, create: Bool) throws -> SymmetricKey {
    let keyFile = directory.appendingPathComponent("qa-outbox.key")
    if FileManager.default.fileExists(atPath: keyFile.path) {
      let raw = try Data(contentsOf: keyFile)
      guard raw.count == 32 else { throw Failure.storage }
      return SymmetricKey(data: raw)
    }
    guard create else { throw Failure.storage }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fresh = SymmetricKey(size: .bits256)
    let raw = fresh.withUnsafeBytes { Data($0) }
    try raw.write(to: keyFile, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
    return fresh
  }

  static func handle(_ method: String, args: [String: Any]) throws -> Any {
    let fm = FileManager.default
    let env = ProcessInfo.processInfo.environment
    if MozeInstanceScope.isQaIsolated(environment: env) {
      guard let support = try? MozeInstanceScope.dataDirectory(environment: env, fileManager: fm) else {
        // Invalid QA scope never falls back to the daily outbox key/directory.
        throw Failure.storage
      }
      let root = URL(fileURLWithPath: support, isDirectory: true)
      let dir = root.appendingPathComponent("app.moze.macos.relay-outbox-v1", isDirectory: true)
      return try transaction(method, args: args, directory: dir, key: { create in
        try isolatedKey(directory: root, create: create)
      })
    }
    let dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                         appropriateFor: nil, create: true)
      .appendingPathComponent("app.moze.macos.relay-outbox-v1", isDirectory: true)
    return try transaction(method, args: args, directory: dir, key: key)
  }

  // Also exercised against a temporary directory and a synthetic key by the
  // isolated Swift harness, without touching Keychain or an installed app.
  static func transaction(_ method: String, args: [String: Any], directory: URL,
                          key: (Bool) throws -> SymmetricKey) throws -> Any {
    lock.lock()
    defer { lock.unlock() }
    guard let scope = args["scope"] as? [String: Any],
      ["readRelayOutbox","writeRelayOutbox"].contains(method) else { throw Failure.scope }
    let id = try identity(scope)
    let fm = FileManager.default
    let file = directory.appendingPathComponent(id)
    let aad = Data(id.utf8)
    var revision = ""
    var old: String?
    let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
    if fm.fileExists(atPath: directory.path) {
      let existing = try fm.attributesOfItem(atPath: directory.path)
      guard (existing[.type] as? FileAttributeType) == .typeDirectory,
        (existing[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
        let mode = (existing[.posixPermissions] as? NSNumber)?.uint16Value,
        mode & 0o077 == 0 else { throw Failure.storage }
    } else if method == "writeRelayOutbox" {
      try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: attrs)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      var mutable = directory
      try mutable.setResourceValues(values)
    }
    if fm.fileExists(atPath: file.path) {
      let attr = try fm.attributesOfItem(atPath: file.path)
      guard (attr[.type] as? FileAttributeType) == .typeRegular,
        let size = (attr[.size] as? NSNumber)?.intValue,
        (28...(limit + 28)).contains(size) else { throw Failure.storage }
      let data = try Data(contentsOf: file)
      let opened = try AES.GCM.open(AES.GCM.SealedBox(combined: data),
                                    using: key(false), authenticating: aad)
      guard let value = String(data: opened, encoding: .utf8) else { throw Failure.storage }
      revision = hex(data)
      old = value
    }
    if method == "readRelayOutbox" {
      var result: [String: Any] = ["storageId": id, "rev": revision]
      result["value"] = old
      return result
    }
    guard args["storageId"] as? String == id, args["expected"] as? String == revision,
      args.keys.contains("value") else { throw Failure.changed }
    if args["value"] is NSNull {
      if old != nil { try fm.removeItem(at: file) }
      return ""
    }
    guard let value = args["value"] as? String, (1...limit).contains(value.utf8.count),
      let payload = try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
      payload["storageId"] as? String == id, payload["v"] as? Int == 1,
      let items = payload["items"] as? [Any], (1...24).contains(items.count) else { throw Failure.scope }
    guard let data = try AES.GCM.seal(Data(value.utf8), using: key(old == nil),
                                      authenticating: aad).combined else { throw Failure.storage }
    try data.write(to: file, options: .atomic)
    return hex(data)
  }
}
