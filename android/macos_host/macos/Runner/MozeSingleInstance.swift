import Foundation
import Darwin

// Scope-aware single-instance control for the macOS app, plus ownership-based
// cleanup of sidecars this data directory launched. Everything here is pure
// Foundation/Darwin so it can be compiled and tested without AppKit, Flutter,
// the user's running app or any network service.

enum MozeInstanceScopeError: Error, LocalizedError {
  case invalidIsolatedDirectory
  case directoryUnavailable(String)

  var errorDescription: String? {
    switch self {
    case .invalidIsolatedDirectory:
      return "隔离验收目录无效；为保护本机工作区，已停止启动本机服务"
    case .directoryUnavailable(let reason):
      return "无法准备 Moze 数据目录：\(reason)"
    }
  }
}

struct MozeInstanceScope: Equatable {
  let uid: uid_t
  let product: String
  let dataDirectory: String

  /// Stable per user + product + data directory. FNV-1a is deterministic across
  /// processes (Swift Hasher is randomized), keeping file names short.
  var scopeHash: String { Self.stableHash("\(uid)|\(product)|\(dataDirectory)") }

  var directoryURL: URL { URL(fileURLWithPath: dataDirectory, isDirectory: true) }
  var lockFileURL: URL { directoryURL.appendingPathComponent("instance-\(scopeHash).lock") }
  var activationFileURL: URL { directoryURL.appendingPathComponent("instance-\(scopeHash).activate") }
  var childrenFileURL: URL { directoryURL.appendingPathComponent("instance-\(scopeHash).children.json") }

  static func stableHash(_ text: String) -> String {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in text.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x100000001b3
    }
    return String(hash, radix: 16)
  }

  /// 509: QA is an explicit mode, never a best-effort hint. Invalid QA paths
  /// fail closed; callers must not fall back to daily preferences or files.
  static func isQaIsolated(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    environment["MOZE_QA_ISOLATED"] == "1"
  }

  /// Lexical normalisation for QA paths. `/tmp` is an alias of `/private/tmp`
  /// on macOS and is resolved before any component is inspected. Dot segments,
  /// NUL/control separators and relative paths are rejected, not normalised.
  private static func lexicalQaPath(_ raw: String) -> String? {
    guard raw.hasPrefix("/"), !raw.contains("\0"), !raw.contains("\n"), !raw.contains("\r") else {
      return nil
    }
    let parts = raw.split(separator: "/", omittingEmptySubsequences: true)
    guard !parts.isEmpty, parts.allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
    let joined = "/" + parts.joined(separator: "/")
    if joined == "/tmp" { return "/private/tmp" }
    if joined.hasPrefix("/tmp/") { return "/private" + joined }
    return joined
  }

  /// True only when every existing component is a real directory (or file) and
  /// none is a symlink. A missing suffix is allowed because it will be created
  /// with 0700 below after the existing prefix passed this check.
  private static func hasNoSymlinkComponents(_ path: String) -> Bool {
    var current = ""
    for component in path.split(separator: "/", omittingEmptySubsequences: true) {
      current += "/" + component
      var info = stat()
      if lstat(current, &info) == 0 {
        if (info.st_mode & S_IFMT) == S_IFLNK { return false }
      } else {
        return true
      }
    }
    return true
  }

  private static func resolveRealpath(_ path: String) -> String? {
    path.withCString { cPath in
      guard let resolved = realpath(cPath, nil) else { return nil }
      defer { free(resolved) }
      return String(cString: resolved)
    }
  }

  /// Resolve and validate the QA data directory. The default legacy location
  /// remains a direct child of /private/tmp named `moze-*`; external evidence
  /// runs must name their own directory through MOZE_QA_ROOT and stay strictly
  /// inside it. Symlinks and real user directories are never accepted.
  private static func validateQaDataDirectory(
    environment: [String: String],
    fileManager: FileManager
  ) throws -> String {
    guard environment["MOZE_QA_ISOLATED"] == "1",
          let raw = environment["MOZE_APP_SUPPORT_DIRECTORY"],
          let lexical = lexicalQaPath(raw) else {
      throw MozeInstanceScopeError.invalidIsolatedDirectory
    }
    let rootEnv = (environment["MOZE_QA_ROOT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let rootLexical: String
    if rootEnv.isEmpty {
      // Legacy /tmp/moze-* child (also used by the pure Swift test harness).
      let leaf = (lexical as NSString).lastPathComponent
      guard (lexical as NSString).deletingLastPathComponent == "/private/tmp",
            leaf.hasPrefix("moze-"), leaf.count >= 8 else {
        throw MozeInstanceScopeError.invalidIsolatedDirectory
      }
      rootLexical = "/private/tmp"
    } else {
      guard let resolvedRoot = lexicalQaPath(rootEnv), resolvedRoot != "/",
            (resolvedRoot.hasPrefix("/Volumes/") && resolvedRoot.contains("/builds/")) ||
              resolvedRoot.hasPrefix("/private/tmp/moze-") else {
        throw MozeInstanceScopeError.invalidIsolatedDirectory
      }
      rootLexical = resolvedRoot
    }
    let rootPrefix = rootLexical.hasSuffix("/") ? rootLexical : rootLexical + "/"
    guard lexical.hasPrefix(rootPrefix), lexical != rootLexical else {
      throw MozeInstanceScopeError.invalidIsolatedDirectory
    }
    guard hasNoSymlinkComponents(rootLexical),
          hasNoSymlinkComponents(lexical) else {
      throw MozeInstanceScopeError.invalidIsolatedDirectory
    }
    // Existing paths must resolve exactly to their lexical path; this catches
    // a symlink in an ancestor that lstat saw only after the missing suffix.
    if fileManager.fileExists(atPath: lexical) {
      guard resolveRealpath(lexical) == lexical else {
        throw MozeInstanceScopeError.invalidIsolatedDirectory
      }
    }
    if rootEnv.isEmpty || rootLexical == "/private/tmp" {
      // /private/tmp itself is system-owned; the target is the private root.
    } else {
      do {
        try fileManager.createDirectory(atPath: rootLexical, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
      } catch {
        throw MozeInstanceScopeError.directoryUnavailable(error.localizedDescription)
      }
      guard let rootReal = resolveRealpath(rootLexical), rootReal == rootLexical else {
        throw MozeInstanceScopeError.invalidIsolatedDirectory
      }
    }
    do {
      try fileManager.createDirectory(atPath: lexical, withIntermediateDirectories: true,
                                     attributes: [.posixPermissions: 0o700])
      try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lexical)
    } catch {
      throw MozeInstanceScopeError.directoryUnavailable(error.localizedDescription)
    }
    var info = stat()
    guard lstat(lexical, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFDIR,
          info.st_uid == getuid(),
          (info.st_mode & 0o077) == 0,
          resolveRealpath(lexical) == lexical else {
      throw MozeInstanceScopeError.invalidIsolatedDirectory
    }
    return lexical
  }

  static func downloadsDirectory(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    fileManager: FileManager = .default
  ) -> URL {
    if isQaIsolated(environment: environment) {
      if let root = try? dataDirectory(environment: environment, fileManager: fileManager) {
        return URL(fileURLWithPath: root, isDirectory: true)
          .appendingPathComponent("Downloads/Moze", isDirectory: true)
      }
      // Fail closed: never point an invalid QA run at the person's Downloads.
      return URL(fileURLWithPath: "/dev/null/moze-qa-unavailable", isDirectory: true)
    }
    return fileManager.homeDirectoryForCurrentUser
      .appendingPathComponent("Downloads/Moze", isDirectory: true)
  }

  static func dataDirectory(
    environment: [String: String],
    fileManager: FileManager = .default
  ) throws -> String {
    let root: URL
    if environment["MOZE_QA_ISOLATED"] == "1" {
      let validated = try validateQaDataDirectory(environment: environment, fileManager: fileManager)
      return validated
    } else {
      do {
        let base = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let bundleId = Bundle.main.bundleIdentifier ?? ""
        let profile = Bundle.main.object(forInfoDictionaryKey: "MozeRuntimeProfile") as? String ?? ""
        let dirName = (bundleId == "app.moze.community.macos" || profile == "community-byo")
          ? "MozeCommunityMac"
          : "MozeMac"
        root = base.appendingPathComponent(dirName, isDirectory: true)
      } catch {
        throw MozeInstanceScopeError.directoryUnavailable(error.localizedDescription)
      }
    }
    do {
      try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
      try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    } catch {
      throw MozeInstanceScopeError.directoryUnavailable(error.localizedDescription)
    }
    return root.standardizedFileURL.path
  }

  static func resolve(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    product: String,
    uid: uid_t = getuid()
  ) throws -> MozeInstanceScope {
    MozeInstanceScope(
      uid: uid,
      product: product,
      dataDirectory: try dataDirectory(environment: environment)
    )
  }
}

/// 509: environment for a child launched by the Mac app.
///
/// Normal daily launches keep their inherited environment. QA starts from an
/// empty dictionary and adds only what the isolated service needs: HOME,
/// temporary/config directories and tool search paths are under the QA root;
/// credentials, proxy variables, MOZE_* host switches and OMB_EXTRA_PATH from
/// the person's shell are never copied. A caller with an invalid QA root gets
/// nil and must refuse to launch the child.
enum MozeChildEnvironment {
  static func make(
    environment: [String: String],
    root: String,
    extras: [String: String] = [:],
    helperPath: String? = nil,
    qaBin: String? = nil
  ) -> [String: String]? {
    guard MozeInstanceScope.isQaIsolated(environment: environment) else {
      var merged = environment
      // Spawned children must never inherit the LaunchServices relaunch bypass marker.
      merged.removeValue(forKey: MozeLaunchParentPolicy.relaunchMarker)
      for (key, value) in extras { merged[key] = value }
      if let helperPath, !helperPath.isEmpty,
         FileManager.default.isExecutableFile(atPath: helperPath + "/opencode") {
        merged["PATH"] = helperPath + ":" + (merged["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
      }
      return merged
    }
    let rootURL = URL(fileURLWithPath: root, isDirectory: true)
    let home = rootURL.appendingPathComponent("home", isDirectory: true)
    let tmp = rootURL.appendingPathComponent("tmp", isDirectory: true)
    let fm = FileManager.default
    for dir in [home, tmp, home.appendingPathComponent(".config", isDirectory: true),
                home.appendingPathComponent(".local/share", isDirectory: true),
                home.appendingPathComponent(".cache", isDirectory: true)] {
      do {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
      } catch {
        return nil
      }
    }
    var pathParts: [String] = []
    if let qaBin, !qaBin.isEmpty { pathParts.append(qaBin) }
    pathParts.append(contentsOf: ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
    var env: [String: String] = [
      "HOME": home.path,
      "CFFIXED_USER_HOME": home.path,
      "TMPDIR": tmp.path + "/",
      "TMP": tmp.path,
      "TEMP": tmp.path,
      "XDG_CONFIG_HOME": home.appendingPathComponent(".config").path,
      "XDG_DATA_HOME": home.appendingPathComponent(".local/share").path,
      "XDG_CACHE_HOME": home.appendingPathComponent(".cache").path,
      "XDG_STATE_HOME": home.appendingPathComponent(".local/state").path,
      "PATH": pathParts.joined(separator: ":"),
      "SHELL": "/bin/sh",
      "USER": "moze-qa",
      "LOGNAME": "moze-qa",
      "LANG": "en_US.UTF-8",
      "LC_ALL": "en_US.UTF-8",
      "NO_COLOR": "1",
      "OMB_QA_ISOLATED": "1",
      "OMB_TEST_SEALED_PATH": "1",
      "OMB_AI_CHECKS": "0",
      "OMB_DISABLE_MODEL_MANIFEST_FETCH": "1",
      "OMB_DISABLE_ANNOUNCEMENTS": "1",
      "GIT_CONFIG_NOSYSTEM": "1",
      "GIT_CONFIG_GLOBAL": "/dev/null",
      "GIT_TERMINAL_PROMPT": "0",
      "GIT_ASKPASS": "/usr/bin/false",
      "SSH_ASKPASS": "/usr/bin/false",
      "GIT_SSH_COMMAND": "ssh -o BatchMode=yes",
    ]
    // Required internal port/token/data variables come from the caller, never
    // from the inherited environment. Never let extras restore a host PATH or
    // HOME/credential variable.
    for (key, value) in extras { env[key] = value }
    env["PATH"] = pathParts.joined(separator: ":")
    env["HOME"] = home.path
    env["CFFIXED_USER_HOME"] = home.path
    env["TMPDIR"] = tmp.path + "/"
    env["OMB_QA_ISOLATED"] = "1"
    return env
  }
}

struct MozeInstanceOwner: Codable, Equatable {
  let pid: Int32
  let startSeconds: Int64
  let startMicros: Int64
  let executablePath: String
  let product: String
  let dataDirectory: String
  let uid: UInt32
  let acquiredAt: Double
}

struct MozeProcessIdentity: Equatable {
  let pid: Int32
  let uid: uid_t
  let startSeconds: Int64
  let startMicros: Int64
  let executablePath: String
}

enum MozeProcessInspector {
  static func canonicalPath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
  }

  static func inspect(pid: pid_t) -> MozeProcessIdentity? {
    guard pid > 0 else { return nil }
    var info = proc_bsdinfo()
    let size = MemoryLayout<proc_bsdinfo>.stride
    let got = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
    guard got == Int32(size) else { return nil }
    var buffer = [CChar](repeating: 0, count: 4096)
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    let path = String(cString: buffer)
    let startSeconds: Int64
    let startMicros: Int64
    if info.pbi_start_tvsec >= UInt64(Int64.max) {
      startSeconds = Int64.max
    } else {
      startSeconds = Int64(info.pbi_start_tvsec)
    }
    if info.pbi_start_tvusec >= UInt64(Int64.max) {
      startMicros = Int64.max
    } else {
      startMicros = Int64(info.pbi_start_tvusec)
    }
    return MozeProcessIdentity(
      pid: pid,
      uid: info.pbi_uid,
      startSeconds: startSeconds,
      startMicros: startMicros,
      executablePath: canonicalPath(path)
    )
  }
}

enum MozeOwnerCheck: Equatable {
  case ok
  case mismatch(String)
}

enum MozeInstanceConflict: Equatable, CustomStringConvertible {
  case invalidScope(String)
  case lockUnavailable(String)
  case unreadableOwner
  case ownerMismatch(String)

  var description: String {
    switch self {
    case .invalidScope(let reason): return "invalidScope(\(reason))"
    case .lockUnavailable(let reason): return "lockUnavailable(\(reason))"
    case .unreadableOwner: return "unreadableOwner"
    case .ownerMismatch(let reason): return "ownerMismatch(\(reason))"
    }
  }
}

enum MozeInstanceDecision {
  case primary(previousOwner: MozeInstanceOwner?)
  case wakeExisting(owner: MozeInstanceOwner)
  case conflict(MozeInstanceConflict)
}

final class MozeInstanceGuard {
  let scope: MozeInstanceScope
  let ownOwner: MozeInstanceOwner

  private let stateLock = NSLock()
  private var lockFD: Int32 = -1
  private var primary = false
  private var activationBaseline = ""
  private var watchTimer: DispatchSourceTimer?
  private let watchQueue = DispatchQueue(label: "app.moze.instance.watch")

  init?(scope: MozeInstanceScope, pid: pid_t = getpid()) {
    guard let identity = MozeProcessInspector.inspect(pid: pid) else { return nil }
    self.scope = scope
    self.ownOwner = MozeInstanceOwner(
      pid: pid,
      startSeconds: identity.startSeconds,
      startMicros: identity.startMicros,
      executablePath: identity.executablePath,
      product: scope.product,
      dataDirectory: scope.dataDirectory,
      uid: UInt32(identity.uid),
      acquiredAt: Date().timeIntervalSince1970
    )
  }

  var isPrimary: Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return primary
  }

  func verify(_ owner: MozeInstanceOwner) -> MozeOwnerCheck {
    if owner.uid != UInt32(scope.uid) { return .mismatch("uid") }
    if owner.product != scope.product { return .mismatch("product") }
    if MozeProcessInspector.canonicalPath(owner.dataDirectory) !=
        MozeProcessInspector.canonicalPath(scope.dataDirectory) {
      return .mismatch("data directory")
    }
    guard let identity = MozeProcessInspector.inspect(pid: pid_t(owner.pid)) else {
      return .mismatch("process not running")
    }
    if identity.uid != uid_t(owner.uid) { return .mismatch("process uid") }
    if identity.startSeconds != owner.startSeconds || identity.startMicros != owner.startMicros {
      return .mismatch("process start time")
    }
    if identity.executablePath != MozeProcessInspector.canonicalPath(owner.executablePath) {
      return .mismatch("executable path")
    }
    return .ok
  }

  /// Tries to become the primary instance for this scope. If a verified owner
  /// already holds the lock, returns .wakeExisting. Never signals or kills any
  /// process; unverifiable holders become .conflict.
  func acquire() -> MozeInstanceDecision {
    let path = scope.lockFileURL.path
    let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else {
      return .conflict(.lockUnavailable("open errno \(errno)"))
    }
    for attempt in 0..<2 {
      if flock(fd, LOCK_EX | LOCK_NB) == 0 {
        let previous = Self.readOwner(fd: fd)
        let baseline = Self.readActivationNonce(at: scope.activationFileURL) ?? ""
        guard Self.writeOwner(fd: fd, owner: ownOwner) else {
          let code = errno
          flock(fd, LOCK_UN)
          close(fd)
          return .conflict(.lockUnavailable("write errno \(code)"))
        }
        stateLock.lock()
        lockFD = fd
        primary = true
        activationBaseline = baseline
        stateLock.unlock()
        return .primary(previousOwner: previous)
      }
      let code = errno
      if code != EWOULDBLOCK && code != EAGAIN && code != EINTR {
        close(fd)
        return .conflict(.lockUnavailable("flock errno \(code)"))
      }
      if let owner = Self.waitForOwner(fd: fd, timeout: 0.4) {
        switch verify(owner) {
        case .ok:
          close(fd)
          return .wakeExisting(owner: owner)
        case .mismatch(let reason):
          // The recorded process may have exited just before it could unlock.
          if MozeProcessInspector.inspect(pid: pid_t(owner.pid)) == nil && attempt == 0 {
            usleep(30_000)
            continue
          }
          close(fd)
          return .conflict(.ownerMismatch(reason))
        }
      }
      // The lock is held, but no valid owner record became readable.
      if attempt == 0 {
        // Allow a slow writer one retry, then fail closed.
        usleep(50_000)
        continue
      }
      close(fd)
      return .conflict(.unreadableOwner)
    }
    close(fd)
    return .conflict(.unreadableOwner)
  }

  /// Writes a fresh activation nonce so the verified primary instance reopens
  /// or reveals its main window. Refuses if ownership changed since acquire().
  @discardableResult
  func wakeExisting(owner: MozeInstanceOwner, nonce: String = UUID().uuidString) -> Bool {
    guard verify(owner) == .ok else { return false }
    let payload: [String: Any] = [
      "nonce": nonce,
      "pid": Int(getpid()),
      "target": Int(owner.pid),
      "at": Date().timeIntervalSince1970,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
      return false
    }
    do {
      try data.write(to: scope.activationFileURL, options: .atomic)
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scope.activationFileURL.path)
      return true
    } catch {
      return false
    }
  }

  /// Watches the activation file for beacons written after this process became
  /// primary. onActivate runs on the main queue.
  @discardableResult
  func startWatching(
    interval: TimeInterval = 0.15,
    callbackQueue: DispatchQueue = .main,
    onActivate: @escaping () -> Void
  ) -> Bool {
    stateLock.lock()
    guard primary else {
      stateLock.unlock()
      return false
    }
    if watchTimer != nil {
      stateLock.unlock()
      return true
    }
    var last = activationBaseline
    let timer = DispatchSource.makeTimerSource(queue: watchQueue)
    timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(30))
    timer.setEventHandler { [weak self] in
      guard let self else { return }
      guard let nonce = Self.readActivationNonce(at: self.scope.activationFileURL), !nonce.isEmpty else {
        return
      }
      if nonce != last {
        last = nonce
        callbackQueue.async { onActivate() }
      }
    }
    watchTimer = timer
    stateLock.unlock()
    timer.resume()
    return true
  }

  func stopWatching() {
    stateLock.lock()
    let timer = watchTimer
    watchTimer = nil
    stateLock.unlock()
    timer?.cancel()
  }

  /// Releases the flock on graceful exit. The lock file stays on disk; a crash
  /// leaves it behind and the kernel releases the flock, so the next launch
  /// takes over and records the leftover owner for diagnostics.
  func release() {
    stopWatching()
    stateLock.lock()
    let fd = lockFD
    lockFD = -1
    primary = false
    stateLock.unlock()
    if fd >= 0 {
      flock(fd, LOCK_UN)
      close(fd)
    }
  }

  static func readActivationNonce(at url: URL) -> String? {
    guard let data = try? Data(contentsOf: url),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    let nonce = object["nonce"] as? String ?? ""
    return nonce.isEmpty ? nil : nonce
  }

  private static func readOwner(fd: Int32) -> MozeInstanceOwner? {
    guard let data = readAll(fd: fd), !data.isEmpty else { return nil }
    return try? JSONDecoder().decode(MozeInstanceOwner.self, from: data)
  }

  private static func waitForOwner(fd: Int32, timeout: TimeInterval) -> MozeInstanceOwner? {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
      if let owner = readOwner(fd: fd), owner.pid > 0 { return owner }
      if Date() >= deadline { return nil }
      usleep(20_000)
    }
  }

  private static func readAll(fd: Int32) -> Data? {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while data.count < 65_536 {
      let n = pread(fd, &buffer, buffer.count, off_t(data.count))
      if n > 0 {
        data.append(contentsOf: buffer[0..<n])
        if n < buffer.count { break }
      } else if n == 0 {
        break
      } else if errno == EINTR {
        continue
      } else {
        return nil
      }
    }
    return data
  }

  private static func writeOwner(fd: Int32, owner: MozeInstanceOwner) -> Bool {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(owner) else { return false }
    guard ftruncate(fd, 0) == 0, lseek(fd, 0, SEEK_SET) == 0 else { return false }
    var offset = 0
    while offset < data.count {
      let written = data.withUnsafeBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return write(fd, base.advanced(by: offset), data.count - offset)
      }
      if written > 0 {
        offset += written
      } else if written < 0 && errno == EINTR {
        continue
      } else {
        return false
      }
    }
    return fsync(fd) == 0
  }
}

struct MozeOwnedChild: Codable, Equatable {
  let pid: Int32
  let startSeconds: Int64
  let startMicros: Int64
  let executablePath: String
  let role: String
  let dataDirectory: String
  let registeredAt: Double
}

struct MozeOrphanCleanupResult: Equatable {
  let terminated: [pid_t]
  let skipped: [pid_t]
}

final class MozeOwnedChildrenRegistry {
  let scope: MozeInstanceScope
  private let lock = NSLock()

  init(scope: MozeInstanceScope) {
    self.scope = scope
  }

  func load() -> [MozeOwnedChild] {
    guard let data = try? Data(contentsOf: scope.childrenFileURL),
          let list = try? JSONDecoder().decode([MozeOwnedChild].self, from: data) else {
      return []
    }
    return list
  }

  private func save(_ list: [MozeOwnedChild]) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(list) else { return }
    try? data.write(to: scope.childrenFileURL, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scope.childrenFileURL.path)
  }

  @discardableResult
  func record(pid: pid_t, role: String, expectedExecutable: String? = nil) -> MozeOwnedChild? {
    guard let identity = MozeProcessInspector.inspect(pid: pid) else { return nil }
    if let expected = expectedExecutable,
       identity.executablePath != MozeProcessInspector.canonicalPath(expected) {
      return nil
    }
    let child = MozeOwnedChild(
      pid: pid,
      startSeconds: identity.startSeconds,
      startMicros: identity.startMicros,
      executablePath: identity.executablePath,
      role: role,
      dataDirectory: scope.dataDirectory,
      registeredAt: Date().timeIntervalSince1970
    )
    lock.lock()
    var list = load().filter { $0.pid != pid }
    list.append(child)
    save(list)
    lock.unlock()
    return child
  }

  func remove(pid: pid_t) {
    lock.lock()
    let list = load().filter { $0.pid != pid }
    save(list)
    lock.unlock()
  }

  /// Terminates only recorded sidecars whose pid is still the same process
  /// (matching start time, executable path, owner uid and data directory).
  /// Anything unverifiable is skipped and never signalled.
  func cleanupOrphans(
    expectedExecutable: String,
    expectedDataDirectory: String,
    terminate: (pid_t) -> Void = { _ = kill($0, SIGTERM) },
    waitForExit: (pid_t, TimeInterval) -> Bool = { pid, timeout in
      let deadline = Date().addingTimeInterval(timeout)
      while Date() < deadline {
        if MozeProcessInspector.inspect(pid: pid) == nil { return true }
        usleep(40_000)
      }
      return MozeProcessInspector.inspect(pid: pid) == nil
    }
  ) -> MozeOrphanCleanupResult {
    let expected = MozeProcessInspector.canonicalPath(expectedExecutable)
    let expectedDir = MozeProcessInspector.canonicalPath(expectedDataDirectory)
    let ownDir = MozeProcessInspector.canonicalPath(scope.dataDirectory)
    lock.lock()
    defer { lock.unlock() }
    let list = load()
    var terminated: [pid_t] = []
    var skipped: [pid_t] = []
    var kept: [MozeOwnedChild] = []
    for child in list {
      guard expectedDir == ownDir,
            MozeProcessInspector.canonicalPath(child.dataDirectory) == ownDir,
            MozeProcessInspector.canonicalPath(child.executablePath) == expected,
            let identity = MozeProcessInspector.inspect(pid: child.pid),
            identity.uid == scope.uid,
            identity.startSeconds == child.startSeconds,
            identity.startMicros == child.startMicros,
            identity.executablePath == expected else {
        skipped.append(child.pid)
        continue
      }
      terminate(child.pid)
      if waitForExit(child.pid, 1.5) {
        terminated.append(child.pid)
      } else {
        kept.append(child)
        skipped.append(child.pid)
      }
    }
    save(kept)
    return MozeOrphanCleanupResult(terminated: terminated, skipped: skipped)
  }
}

enum MozeLoopbackPort {
  static func isAvailable(_ port: UInt16) -> Bool {
    guard port > 0 else { return false }
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var reuse: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(port).bigEndian
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    return withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
      }
    }
  }

  /// Picks the first pair (port, port + 1) that is free, stepping by two like
  /// the server/webhook and companion/control pairs. Never probes or signals
  /// the process occupying a busy port; it simply moves on.
  static func choose(
    startingAt preferred: UInt16,
    attempts: Int = 100,
    isAvailable: (UInt16) -> Bool = MozeLoopbackPort.isAvailable
  ) -> UInt16 {
    for offset in 0..<max(1, attempts) {
      let first = Int(preferred) + offset * 2
      guard first > 0, first + 1 <= 65_535 else { break }
      let port = UInt16(first)
      if isAvailable(port), isAvailable(port &+ 1) { return port }
    }
    return preferred
  }
}

/// Preference store that isolates MOZE_QA_ISOLATED=1 runs to a private plist
/// inside MOZE_APP_SUPPORT_DIRECTORY so tests never touch the daily app's
/// UserDefaults domain.
final class MozeDefaults {
  static let shared = MozeDefaults()

  private let lock = NSLock()
  private let isolatedFileURL: URL?
  private let qaBlocked: Bool
  private var cache: [String: Any]

  init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    if MozeInstanceScope.isQaIsolated(environment: environment) {
      if let dir = try? MozeInstanceScope.dataDirectory(environment: environment) {
        let url = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("qa-preferences.plist")
        self.isolatedFileURL = url
        self.qaBlocked = false
        if let data = try? Data(contentsOf: url),
           let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
          self.cache = dict
        } else {
          self.cache = [:]
        }
      } else {
        // QA was requested but its directory is unsafe. Stay in memory-only,
        // unusable mode: never read or write the person's UserDefaults.
        self.isolatedFileURL = nil
        self.qaBlocked = true
        self.cache = [:]
      }
    } else {
      self.isolatedFileURL = nil
      self.qaBlocked = false
      self.cache = [:]
    }
  }

  private func saveLocked() {
    guard let url = isolatedFileURL else { return }
    guard let data = try? PropertyListSerialization.data(fromPropertyList: cache, format: .binary, options: 0) else { return }
    try? data.write(to: url, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  func object(forKey key: String) -> Any? {
    if qaBlocked { return nil }
    guard isolatedFileURL != nil else { return UserDefaults.standard.object(forKey: key) }
    lock.lock(); defer { lock.unlock() }
    return cache[key]
  }

  func bool(forKey key: String) -> Bool {
    if qaBlocked { return false }
    guard isolatedFileURL != nil else { return UserDefaults.standard.bool(forKey: key) }
    lock.lock(); defer { lock.unlock() }
    if let b = cache[key] as? Bool { return b }
    if let n = cache[key] as? NSNumber { return n.boolValue }
    return false
  }

  func string(forKey key: String) -> String? {
    if qaBlocked { return nil }
    guard isolatedFileURL != nil else { return UserDefaults.standard.string(forKey: key) }
    lock.lock(); defer { lock.unlock() }
    return cache[key] as? String
  }

  func integer(forKey key: String) -> Int {
    if qaBlocked { return 0 }
    guard isolatedFileURL != nil else { return UserDefaults.standard.integer(forKey: key) }
    lock.lock(); defer { lock.unlock() }
    return (cache[key] as? NSNumber)?.intValue ?? 0
  }

  func double(forKey key: String) -> Double {
    if qaBlocked { return 0 }
    guard isolatedFileURL != nil else { return UserDefaults.standard.double(forKey: key) }
    lock.lock(); defer { lock.unlock() }
    return (cache[key] as? NSNumber)?.doubleValue ?? 0.0
  }

  func dictionary(forKey key: String) -> [String: Any]? {
    if qaBlocked { return nil }
    guard isolatedFileURL != nil else { return UserDefaults.standard.dictionary(forKey: key) }
    lock.lock(); defer { lock.unlock() }
    return cache[key] as? [String: Any]
  }

  func set(_ value: Any?, forKey key: String) {
    if qaBlocked { return }
    guard isolatedFileURL != nil else { UserDefaults.standard.set(value, forKey: key); return }
    lock.lock(); defer { lock.unlock() }
    if let value {
      cache[key] = value
    } else {
      cache.removeValue(forKey: key)
    }
    saveLocked()
  }

  func removeObject(forKey key: String) {
    if qaBlocked { return }
    guard isolatedFileURL != nil else { UserDefaults.standard.removeObject(forKey: key); return }
    lock.lock(); defer { lock.unlock() }
    cache.removeValue(forKey: key)
    saveLocked()
  }
}


/// 805: launching the executable directly from Terminal, a shell script or an
/// agent gives the process a non-launchd parent (`getppid() != 1`). macOS TCC
/// then attributes microphone/camera requests to that parent instead of Moze,
/// which can crash the process on audio capture. Re-launch through LaunchServices
/// (`NSWorkspace`) before touching Flutter or the single-instance lock so the
/// responsible process is Moze.app itself.
enum MozeLaunchParentPolicy {
  static let relaunchMarker = "MOZE_LAUNCHD_RELAUNCH"

  static func isLaunchdParent(parentPid: Int32 = getppid()) -> Bool {
    parentPid == 1
  }

  static func needsLaunchdRelaunch(
    arguments: [String],
    parentPid: Int32,
    environment: [String: String],
    bundlePathExtension: String,
    bundleIdentifier: String?,
    isQaIsolated: Bool
  ) -> Bool {
    guard parentPid != 1 else { return false }
    guard !isQaIsolated, environment[relaunchMarker] != "1" else { return false }
    guard bundlePathExtension == "app", let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
    if arguments.contains("--moze-build-probe-v1") { return false }
    return true
  }
}
