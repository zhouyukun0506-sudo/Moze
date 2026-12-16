#!/usr/bin/env python3
"""Compile the actual Mac importer in a sandbox rooted at a synthetic directory."""
import argparse
import hashlib
import subprocess
import tempfile
from pathlib import Path

bridge = Path(__file__).resolve().parents[2] / "macos_host/macos/Runner/MozeFrontendBridge.swift"

def harness(src):
    legacy = "private func importWorkspaceFile(url: URL) throws -> String {" in src
    if legacy:
        body = src[src.index("  private func importWorkspaceFile(url: URL)"):src.index("  private func exportMacDiagnostics(")]
        body += """
  private func importWorkspaceFiles(urls: [URL]) throws -> [String: Any] {
    let saved = try urls.map { try self.importWorkspaceFile(url: $0) }
    return ["count": saved.count, "folder": "imports", "names": saved]
  }
"""
    else:
        body = src[src.index("  // MARK: - Exclusive file publication"):src.index("  private func exportMacDiagnostics(")]
        assert "value = try self.importWorkspaceFiles(urls: urls)" in src
    extra = ""
    if not legacy:
        body += src[src.index("  // MARK: - Scoped workspace mutations"):src.index("  private func resolveAllowedFile")]
        body += r'''
  func export(_ data: Data, name: String) throws -> URL {
    try saveUnique(data, name:name, base:base, folder:"exports")
  }
  func trash(_ dir: URL) -> [[String: Any]] { trashedFiles(in:dir) }
  func mutate(_ op: String, source: URL, target: URL? = nil, newName: String = "", extra: [String:Any] = [:]) throws -> URL {
    var args: [String:Any] = ["operation":op,"path":source.path,"workspaceRoot":try userWorkspaceRoot().path,"newName":newName]
    if let target {args["directory"] = target.path}
    for (key,value) in extra {args[key] = value}
    let result = try mutateWorkspaceFile(args)
    return URL(fileURLWithPath:result["path"] as! String)
  }
'''
        # Intercept only the write syscall; the default case calls the real kernel.
        assert body.count("Darwin.write(") == 1
        body = body.replace("Darwin.write(", "testWrite(")
        extra = r'''
test("stalled source, symlink and no-clobber") {
  let h=try Harness("errors"), a=try make(600), link=sources.appendingPathComponent("alias.txt")
  try fm.createSymbolicLink(at:link,withDestinationURL:a)
  let out=try h.batch([link, a])
  try check(out["count"] as? Int == 1 && out["failedCount"] as? Int == 1, "source symlink refused")
  let long = String(repeating:"文",count:83) + ".md"
  let f = try make(601,long), g = try make(602,long)
  let batch=try h.batch([f,g])
  let names=batch["names"] as? [String] ?? []
  try check(names.count == 2 && names.allSatisfy{ $0.utf8.count <= 255 && $0.hasSuffix(".md") } &&
   names.map { try digest(h.imports().appendingPathComponent($0)) } == [digest(f),digest(g)], "multibyte long name preserves extension")
}
test("other exports") {
  let h=try Harness("exports")
  for name in ["doc.txt","archive.ombbackup","usage.csv","diagnostics.json","../outsider"] {
    let files = try (1...3).map { try h.export(Data("payload-\($0)".utf8),name:name) }
    try check(Set(files).count == 3 && files.map { try Data(contentsOf:$0) } == (1...3).map { Data("payload-\($0)".utf8) } &&
      files.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == "exports" }, "exclusive export: \(name)")
  }
}
test("mutations") {
  let h=try Harness("ops"), work=try h.userWorkspaceRoot()
  let input=try make(640), sha=try digest(input)
  _ = try h.batch([input])
  let file=try h.imports().appendingPathComponent("same.txt")
  let copy=try h.mutate("copy", source:file, target:work)
  try check(digest(copy)==sha && digest(file)==sha,"copy checked byte-for-byte")
  let moved=try h.mutate("move",source:file,target:work)
  try check(copy != moved && digest(copy)==sha && digest(moved)==sha && !fm.fileExists(atPath:file.path),"move refuses clobber and preserves existing sibling")
  try check((try? h.mutate("rename",source:copy,newName:moved.lastPathComponent)) == nil && digest(moved)==sha,"rename conflict refused")
  try check((try? h.mutate("trash",source:copy,extra:["expectedSize":123456])) == nil && digest(copy)==sha,"stale size rejected")
  try check((try? h.mutate("trash",source:copy,extra:["expectedModified":1])) == nil && digest(copy)==sha,"stale mtime rejected")
  try check((try? h.mutate("trash",source:copy,extra:["workspaceRoot":"wrong"])) == nil && digest(copy)==sha,"stale workspace rejected")
  let renamed=try h.mutate("rename",source:moved,newName:"可恢复.txt")
  let trashed=try h.mutate("trash",source:renamed)
  let records = h.trash(work)
  print("TRASH", records, "reported",trashed.path,"on disk",fm.fileExists(atPath:trashed.path),"old",fm.fileExists(atPath:renamed.path))
  try check(records.count == 1 && records[0]["path"] as? String == trashed.path &&
    digest(trashed)==sha && !fm.fileExists(atPath:renamed.path), "trash discoverable with intact content")
  try Data("competitor".utf8).write(to:renamed, options:.withoutOverwriting)
  let restored=try h.mutate("restore",source:trashed)
  try check(h.trash(work).isEmpty && digest(restored)==sha && restored != renamed &&
    Data(contentsOf:renamed)==Data("competitor".utf8), "restore collision preserves both files")
  let link=work.appendingPathComponent("alias")
  try fm.createSymbolicLink(at:link,withDestinationURL:sources)
  try check((try? h.mutate("rename",source:link.appendingPathComponent("640/same.txt"),newName:"other")) == nil &&
    digest(input)==sha, "rename refuses symlink in parent chain")
  try check((try? h.mutate("copy",source:copy,target:link)) == nil &&
    (try? h.mutate("copy",source:copy,target:sources)) == nil, "copy outside or via symlink refused")
}
test("storage fault") {
  let h=try Harness("storage"), a=try make(700), b=try make(701), c=try make(702)
  let old=try digest(a)
  _ = try h.batch([a])
  injectIO = .noSpace
  let result=try h.batch([b,c])
  injectIO = .normal
  try check(result["count"] as? Int == 0 && result["failedCount"] as? Int == 2 &&
   fm.contentsOfDirectory(atPath:h.imports().path)==["same.txt"] &&
   digest(h.imports().appendingPathComponent("same.txt")) == old && digest(a) == old,
   "injected ENOSPC after partial write: existing file intact, counts and cleanup")
  injectIO = .truncation
  let partial=try h.batch([b])
  injectIO = .normal
  try check(partial["count"] as? Int == 0 && fm.contentsOfDirectory(atPath:h.imports().path)==["same.txt"],
    "injected false full write: length mismatch and cleanup")
  injectIO = .replace(b)
  let changed=try h.batch([b])
  injectIO = .normal
  try check(changed["count"] as? Int == 0 && fm.contentsOfDirectory(atPath:h.imports().path)==["same.txt"],
    "source replaced mid-copy, no corrupted publication")
}

'''
    return r'''
import Foundation
import CryptoKit
import Darwin
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory:true)
let fm = FileManager.default
enum IOFault {case normal, noSpace, truncation, replace(URL)}
var injectIO = IOFault.normal
func testWrite(_ fd:Int32,_ ptr:UnsafeRawPointer,_ n:Int)->Int {
  switch injectIO {
  case .normal: return Darwin.write(fd,ptr,n)
  case .noSpace: _ = Darwin.write(fd,ptr,min(2,n)); errno = ENOSPC;return -1
  case .truncation: _ = Darwin.write(fd,ptr,min(2,n));return n
  case .replace(let url): try! Data("other".utf8).write(to:url,options:.atomic);return Darwin.write(fd,ptr,n)
  }
}
func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
  if try !value() { throw NSError(domain:"Test", code:1, userInfo:[NSLocalizedDescriptionKey:label]) }
  print("PASS", label)
}
func digest(_ url: URL) throws -> String {
  SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}
final class Harness {
  private let base: URL
  init(_ label: String) throws {
    base = root.appendingPathComponent(label, isDirectory: true)
    try fm.createDirectory(at: base, withIntermediateDirectories: false)
  }
  func supportDirectory() throws -> URL { base }
  func userWorkspaceRoot() throws -> URL {
    let work = base.appendingPathComponent("workspaces/default", isDirectory: true)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    return work
  }
  static func error(_ msg: String) -> NSError {
    NSError(domain:"Import", code:1, userInfo:[NSLocalizedDescriptionKey:msg])
  }
  func batch(_ urls: [URL]) throws -> [String: Any] { try importWorkspaceFiles(urls: urls) }
  func imports() throws -> URL { try userWorkspaceRoot().appendingPathComponent("imports", isDirectory:true) }
''' + body + r'''
}
let sources = root.appendingPathComponent("inputs")
func make(_ index: Int, _ name: String = "same.txt") throws -> URL {
  let dir = sources.appendingPathComponent(String(index), isDirectory:true)
  try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  let item = dir.appendingPathComponent(name)
  try Data("payload-\(index)".utf8).write(to:item, options:.withoutOverwriting)
  return item
}
final class Report {
  var pairs: [(String,String)] = []
  var failures: [String] = []
  let lock = NSLock()
  func add(_ input: URL, _ batch: [String: Any]) throws {
    let name = (batch["names"] as? [String])?.first ?? ""
    guard batch["count"] as? Int == 1, !name.isEmpty else { throw Harness.error("missing result \(batch)") }
    let sha = try digest(input)
    lock.lock(); defer { lock.unlock() }
    pairs.append((name,sha))
  }
  func fail(_ error: Error) {
    lock.lock(); defer { lock.unlock() }
    failures.append(error.localizedDescription)
  }
}
func run(_ n: Int, concurrent: Bool, label: String) throws {
  let h = try Harness(label), folder = try h.imports()
  let inputs = try (0..<n).map { try make((concurrent ? 200 : n * 100) + $0) }
  let before = try inputs.map(digest)
  let r = Report()
  let save: (Int) -> Void = { i in
    do { try r.add(inputs[i], h.batch([inputs[i]])) } catch { r.fail(error) }
  }
  if concurrent { DispatchQueue.concurrentPerform(iterations:n, execute:save) }
  else { (0..<n).forEach(save) }
  let names = try fm.contentsOfDirectory(atPath:folder.path)
  let outputs = try names.sorted().map { ($0, try digest(folder.appendingPathComponent($0))) }
  let actual = Dictionary(uniqueKeysWithValues:outputs)
  let mismatches = r.pairs.filter { actual[$0.0] != $0.1 }
  print("RESULT", label, "input", n, "returned", r.pairs.count, "disk", names.count,
    "shaMismatch", mismatches.count, "errors", r.failures, "mismatches", mismatches)
  for (name, sha) in r.pairs.sorted(by: { $0.0 < $1.0 }) {
    print("SHA", label, name, "expected", sha, "disk", actual[name] ?? "missing")
  }
  try check(before == inputs.map(digest), "\(label) originals SHA-256")
  try check(r.failures.isEmpty && r.pairs.count == n && names.count == n &&
    mismatches.isEmpty && Set(before) == Set(actual.values), "\(label) published names match every original SHA-256")
}
var failed = 0
func test(_ label: String, _ body: () throws -> Void) {
  do { try body() } catch { failed += 1; print("FAIL", label, error.localizedDescription) }
}
test("3 same name") { try run(3, concurrent:false, label:"serial3") }
test("100 same name") { try run(100, concurrent:false, label:"serial100") }
test("100 concurrent") { try run(100, concurrent:true, label:"parallel100") }
test("same batch") {
  let h = try Harness("batch"), a = try make(410), b = try make(411)
  let dup = try make(412)
  try Data(contentsOf:a).write(to:dup)
  let out = try h.batch([a,a,b,dup])
  let names = out["names"] as? [String] ?? []
  try check(out["count"] as? Int == 2 && out["duplicateCount"] as? Int == 2 &&
    out["failedCount"] as? Int == 0 && names.count == 2 &&
    names.map { try digest(h.imports().appendingPathComponent($0)) } == [digest(a), digest(b)], "dedup by identity or same-name SHA only within one batch")
}
test("partial result") {
  let h = try Harness("partial"), a = try make(420), b = try make(421)
  let out = try h.batch([a,sources.appendingPathComponent("missing"),b])
  try check(out["count"] as? Int == 2 && out["failedCount"] as? Int == 1 &&
    fm.contentsOfDirectory(atPath:h.imports().path).count == 2, "partial result reports published files only")
}
test("symlink") {
  let h = try Harness("symlink"), a = try make(430)
  let outDir = root.appendingPathComponent("other")
  try fm.createDirectory(at:outDir, withIntermediateDirectories:false)
  try fm.createSymbolicLink(at:h.imports(), withDestinationURL:outDir)
  let out = try? h.batch([a])
  try check((out?["count"] as? Int ?? 0) == 0 &&
    fm.contentsOfDirectory(atPath:outDir.path).isEmpty, "imports symlink refused")
}
''' + extra + r'''
exit(failed == 0 ? 0 : 1)
'''

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bridge", type=Path, default=bridge)
    args = parser.parse_args()
    src = args.bridge.read_text()
    print("BRIDGE SHA256", hashlib.sha256(src.encode()).hexdigest(), flush=True)
    with tempfile.TemporaryDirectory(prefix="moze-file-isolated-") as t:
        path = Path(t)
        test = path / "main.swift"
        test.write_text(harness(src))
        binary = path / "test"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", str(test), "-o", str(binary)], check=True)
        raise SystemExit(subprocess.run([str(binary), t]).returncode)

if __name__ == "__main__":
    main()
