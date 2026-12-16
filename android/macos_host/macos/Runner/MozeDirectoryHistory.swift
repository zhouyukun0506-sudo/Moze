import Foundation
import CryptoKit
import Darwin

// Session-only capability. No file URLs, directory bookmarks or source text are
// persisted, logged or sent to the model. Owned by one private serial queue.
final class MozeDirectoryHistory {
  enum Failure: Error { case denied, changed, stale, limit, write, rescued }
  private static let limit = 256 * 1024
  private static let files = 128
  private static let total = 8 * 1024 * 1024
  private static let allowed: Set<String> = [
    "c", "cc", "cpp", "cs", "css", "dart", "go", "h", "hpp", "html", "java", "js",
    "jsx", "kt", "kts", "m", "md", "mm", "py", "rb", "rs", "swift", "ts", "tsx", "txt"
  ]
  private struct Entry {
    let components: [String]
    let original: Data
    let identity: String
    var name: String { components.joined(separator: "/") }
  }
  private struct Review {
    let fileID: String
    let receipt: String
    let bytes: Data
    let info: stat
  }
  let token = UUID().uuidString
  let title: String
  private let root: Int32
  private let url: URL
  private var entries = [String: Entry]()
  private var sortedIDs = [String]()
  private var truncated = false
  private var baselineLimited = false
  private var addedIDs = [String: String]()
  private var review: Review?
  private var count = 0
  private var traversed = 0
  private var budget = 0
  private var scoped = false

  init(url: URL) throws {
    guard url.isFileURL, url.path != "/", !url.lastPathComponent.hasPrefix(".") else { throw Failure.denied }
    self.url = url
    title = url.lastPathComponent
    let started = url.startAccessingSecurityScopedResource()
    root = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard root >= 0 else {
      if started { url.stopAccessingSecurityScopedResource() }
      throw Failure.denied
    }
    scoped = started
    var baseline = [String: Entry]()
    collect(root, [], into: &baseline)
    entries = baseline
    baselineLimited = truncated
    sortedIDs = entries.keys.sorted { entries[$0]!.name < entries[$1]!.name }
  }

  deinit {
    Darwin.close(root)
    if scoped { url.stopAccessingSecurityScopedResource() }
  }

  private func validRoot() -> Bool {
    var saved = stat(), current = stat()
    return fstat(root, &saved) == 0 && lstat(url.path, &current) == 0 &&
      saved.st_dev == current.st_dev && saved.st_ino == current.st_ino &&
      current.st_mode & S_IFMT == S_IFDIR
  }

  private func collect(_ fd: Int32, _ prefix: [String], into snapshot: inout [String: Entry]) {
    // dup shares the directory cursor with prior scans. Reopen "." relative
    // to the pinned descriptor, never via a caller-supplied path.
    let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard copy >= 0 else { truncated = true; return }
    guard let stream = fdopendir(copy) else { Darwin.close(copy); truncated = true; return }
    defer { closedir(stream) }
    while let cursor = readdir(stream) {
      if count >= Self.files || traversed >= 4096 || budget >= Self.total { truncated = true; return }
      traversed += 1
      var entry = cursor.pointee
      let key = withUnsafePointer(to: &entry.d_name) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.d_namlen) + 1) {
          String(validatingUTF8: $0)
        }
      }
      guard let name = key, !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
            !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
            !["node_modules","build","dist","Pods","target","DerivedData","vendor","Library"].contains(name)
      else { continue }
      var attrs = stat()
      guard fstatat(fd, name, &attrs, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
      let parts = prefix + [name]
      if attrs.st_mode & S_IFMT == S_IFDIR {
        guard prefix.count < 4 else { truncated = true; continue }
        let child = openat(fd, name, O_DIRECTORY | O_CLOEXEC | O_RDONLY | O_NOFOLLOW)
        if child >= 0 {
          collect(child, parts, into: &snapshot)
          Darwin.close(child)
        } else { truncated = true }
      } else if attrs.st_mode & S_IFMT == S_IFREG,
                attrs.st_nlink == 1, attrs.st_size <= Self.limit,
                Self.allowed.contains((name as NSString).pathExtension.lowercased()),
                !["credential","secret","password","private_key","token"].contains(where: name.lowercased().contains),
                let (bytes, info) = try? Self.readFile(fd, name) {
        guard budget + bytes.count <= Self.total else { truncated = true; continue }
        let birth = info.st_birthtimespec
        let identity = "\(info.st_dev):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec)"
        snapshot[UUID().uuidString] = Entry(components: parts, original: bytes, identity: identity)
        budget += bytes.count
        count += 1
      }
    }
  }

  private static func same(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
      a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
      a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
      a.st_mode == b.st_mode && a.st_uid == b.st_uid && a.st_nlink == 1 && b.st_nlink == 1
  }

  private static func readFile(_ fd: Int32, _ name: String) throws -> (Data, stat) {
    let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard file >= 0 else { throw Failure.denied }
    defer { Darwin.close(file) }
    var info = stat(), after = stat()
    guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_nlink == 1, info.st_size >= 0, info.st_size <= Self.limit,
          info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) == 0 else { throw Failure.denied }
    var bytes = Data(count: Int(info.st_size))
    let size = Int(info.st_size)
    let got = bytes.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, size) }
    guard got == size, fstat(file, &after) == 0, same(info, after), !bytes.contains(0),
          String(data: bytes, encoding: .utf8) != nil else { throw Failure.changed }
    return (bytes, info)
  }

  private func access<T>(_ entry: Entry, _ action: (Int32, String) throws -> T) throws -> T {
    guard validRoot(), let name = entry.components.last else { throw Failure.stale }
    var parent = dup(root)
    guard parent >= 0 else { throw Failure.denied }
    defer { Darwin.close(parent) }
    for c in entry.components.dropLast() {
      let next = openat(parent, c, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY)
      guard next >= 0 else { throw Failure.denied }
      Darwin.close(parent)
      parent = next
    }
    return try action(parent, name)
  }

  func listing() throws -> [String: Any] {
    guard validRoot() else { throw Failure.stale }
    count = 0; traversed = 0; budget = 0; truncated = false
    var snapshot = [String: Entry]()
    collect(root, [], into: &snapshot)
    guard validRoot() else { throw Failure.stale }
    var latest = [String: Entry]()
    for item in snapshot.values { latest[item.name] = item }
    let baseline = Set(entries.values.map { $0.name })
    var additions = latest.filter { !baseline.contains($0.key) }
    var rows = [[String: Any]]()
    for id in sortedIDs {
      let entry = entries[id]!
      var path = entry.name
      let state: String
      if let now = latest[path] {
        state = now.original == entry.original ? "clean" : "modified"
      } else {
        let missing = (try? access(entry) { folder, name in
          var attrs = stat()
          return fstatat(folder, name, &attrs, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
        }) == true
        if missing, let move = additions.first(where: { $0.value.identity == entry.identity }) {
          state = "renamed"
          path += " → " + move.key
          additions.removeValue(forKey: move.key)
        } else {
          state = missing ? "deleted" : "unavailable"
        }
      }
      rows.append(["id": id, "path": path, "state": state])
    }
    // Additions are visibility only: only a new user binding can establish
    // a writable baseline. preview()/apply() still require an original ID.
    var ids = [String: String]()
    for name in additions.keys.sorted() {
      if rows.count >= Self.files { truncated = true; break }
      let id = addedIDs[name] ?? UUID().uuidString
      ids[name] = id
      rows.append(["id": id, "path": name, "state": "added"])
    }
    addedIDs = ids
    return ["binding": token, "name": title, "files": rows, "limited": baselineLimited || truncated]
  }

  func preview(id: String) throws -> [String: Any] {
    review = nil
    guard let entry = entries[id] else { throw Failure.denied }
    let (bytes, attrs) = try access(entry) { try Self.readFile($0, $1) }
    let receipt = UUID().uuidString
    review = Review(fileID: id, receipt: receipt, bytes: bytes, info: attrs)
    return ["id": id, "path": entry.name, "review": receipt,
            "before": String(decoding: entry.original, as: UTF8.self),
            "after": String(decoding: bytes, as: UTF8.self),
            "digest": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()]
  }

  func reviewedName(id: String, receipt: String) -> String? {
    guard let review, review.fileID == id, review.receipt == receipt,
          let entry = entries[id] else { return nil }
    return title + "/" + entry.name
  }

  // UI asks for an explicit confirmation with the native path before calling
  // this. The single-use receipt pins the exact preview, not just the filename.
  func apply(id: String, receipt: String, edited: String?) throws {
    guard let r = review, r.receipt == receipt, r.fileID == id, let entry = entries[id]
    else { throw Failure.stale }
    review = nil
    let replacement = edited.map { Data($0.utf8) } ?? entry.original
    guard replacement.count <= Self.limit, !replacement.contains(0) else { throw Failure.limit }
    try access(entry) { dir, name in
      let (current, info) = try Self.readFile(dir, name)
      guard current == r.bytes, Self.same(info, r.info) else { throw Failure.changed }
      guard info.st_uid == getuid(), info.st_mode & 0o7000 == 0,
            faccessat(dir, name, W_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0
      else { throw Failure.denied }
      if current == replacement { return }
      let original = openat(dir, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
      guard original >= 0 else { throw Failure.denied }
      defer { Darwin.close(original) }
      var verify = stat()
      guard fstat(original, &verify) == 0, Self.same(info, verify),
            flock(original, LOCK_EX | LOCK_NB) == 0 else { throw Failure.changed }
      let temp = ".moze-review-" + UUID().uuidString
      let stage = openat(dir, temp, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
      guard stage >= 0 else { throw Failure.write }
      var swapped = false
      defer {
        Darwin.close(stage)
        if !swapped { unlinkat(dir, temp, 0) }
      }
      guard replacement.withUnsafeBytes({ Darwin.write(stage, $0.baseAddress, $0.count) }) == replacement.count,
            fcopyfile(original, stage, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0,
            fchmod(stage, info.st_mode & 0o777) == 0, fsync(stage) == 0
      else { throw Failure.write }
      // Re-open from the root after staging. Refuse detached or renamed parents.
      let validParent = try access(entry) { check, _ in
        var a = stat(), b = stat()
        return fstat(dir, &a) == 0 && fstat(check, &b) == 0 && a.st_ino == b.st_ino && a.st_dev == b.st_dev
      }
      let (last, final) = try Self.readFile(dir, name)
      guard validParent, last == r.bytes, Self.same(info, final) else { throw Failure.changed }
      guard renameatx_np(dir, temp, dir, name, UInt32(RENAME_SWAP)) == 0 else { throw Failure.write }
      swapped = true
      // A concurrent replace cannot silently consume another writer's bytes.
      // Restore the raced file only if our own staged content is still in place.
      guard let (displaced, previous) = try? Self.readFile(dir, temp),
            displaced == current, Self.same(previous, info) else {
        var own = stat()
        if let (live, liveInfo) = try? Self.readFile(dir, name), live == replacement,
           fstat(stage, &own) == 0, Self.same(liveInfo, own),
           renameatx_np(dir, temp, dir, name, UInt32(RENAME_SWAP)) == 0 {
          swapped = false
          throw Failure.changed
        }
        throw Failure.rescued
      }
      guard unlinkat(dir, temp, 0) == 0 else { throw Failure.rescued }
    }
  }
}
