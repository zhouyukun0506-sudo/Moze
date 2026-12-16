#!/usr/bin/env python3
"""Run the production GGUF importer against temporary files. No app, UI or real preferences."""
import re
import subprocess
import tempfile
from pathlib import Path


def harness(bridge):
    method = bridge.split("  private func importLocalLlmModel()", 1)[1].split(
        "\n  private func deleteLocalLlmModel(", 1
    )[0]
    start = method.index("    guard let source = chosen")
    end = method.index("    return try localLlmStatus()", start)
    operation = method[start:end]
    # Replace only preference writes and the copy syscall boundary. Everything
    # from source validation to publication is extracted verbatim every run.
    operation, writes = re.subn(
        r'UserDefaults\.standard\.set\(dest\.path, forKey: "moze\.localLlm\.selectedModel"\)',
        "selected = dest.path", operation,
    )
    operation, copies = re.subn(
        r"try (?:fm|FileManager\.default)\.copyItem\(at: ", "try testCopy(at: ", operation,
    )
    if writes != 1 or copies != 1 or "UserDefaults" in operation or "NSOpenPanel" in operation:
        raise ValueError("Importer shape changed: review the isolation boundaries")
    return r'''
import Foundation
import Darwin

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
let original = Data("original gguf".utf8), incoming = Data("new gguf data".utf8)
let contender = Data("independent writer".utf8)
final class Harness {
  let dir = root.appendingPathComponent("models", isDirectory: true)
  let downloads = root.appendingPathComponent("incoming", isDirectory: true)
  var selected = "previous"
  enum Fault { case none, fullDisk, competitor, truncated, replacedSource }
  var fault: Fault = .none
  var copies = 0
  static func error(_ message: String) -> NSError {
    NSError(domain: "Import", code: 12, userInfo: [NSLocalizedDescriptionKey: message])
  }
  func localLlmModelsDir() throws -> URL { dir }
  func testCopy(at source: URL, to staged: URL) throws {
    copies += 1
    switch fault {
    case .fullDisk:
      try Data([1]).write(to: staged)
      throw CocoaError(.fileWriteOutOfSpace)
    case .competitor:
      try fm.copyItem(at: source, to: staged)
      try contender.write(to: dir.appendingPathComponent(source.lastPathComponent), options: .withoutOverwriting)
    case .truncated:
      try Data([1]).write(to: staged)
    case .replacedSource:
      let modified = try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
      try fm.copyItem(at: source, to: staged)
      try incoming.write(to: source, options: .atomic)
      try fm.setAttributes([.modificationDate:modified], ofItemAtPath:source.path)
    case .none:
      try fm.copyItem(at: source, to: staged)
    }
  }
  @discardableResult func run(_ chosen: URL?) throws -> Any? {
''' + operation + r'''
    return selected
  }
  func refusal(_ source: URL) throws {
    let old = selected
    var rejected = false
    do { try run(source) } catch { rejected = true }
    try check(rejected && selected == old, "refusal preserves selected model")
  }
}

func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
  guard try value() else { throw Harness.error("FAILED: \(label)") }
  print("PASS \(label)")
}

func main() throws {
  let h = Harness()
  for dir in [h.dir, h.downloads] {
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
  }
  let existing = h.dir.appendingPathComponent("one.gguf")
  try original.write(to: existing)
  try h.run(nil)
  try check(h.selected == "previous", "cancel is a no-op")
  try h.run(existing)
  try check(h.selected == existing.path && h.copies == 0 && Data(contentsOf: existing) == original,
            "selecting the original reuses it without copying")
  let duplicate = h.downloads.appendingPathComponent("one.gguf")
  try incoming.write(to: duplicate)
  h.selected = "another model"
  try h.refusal(duplicate)
  try check(h.copies == 0 && Data(contentsOf: existing) == original && Data(contentsOf: duplicate) == incoming,
            "same name cannot replace either original")
  let hardLink = h.downloads.appendingPathComponent("alias", isDirectory: true)
  try fm.createDirectory(at: hardLink, withIntermediateDirectories: false)
  let same = hardLink.appendingPathComponent("one.gguf")
  try fm.linkItem(at: existing, to: same)
  try h.run(same)
  try check(h.copies == 0 && h.selected == existing.path && Data(contentsOf: same) == original,
            "same inode through a hard link is safe")
  let link = h.downloads.appendingPathComponent("symlink.gguf")
  try fm.createSymbolicLink(at: link, withDestinationURL: existing)
  try h.refusal(link)
  try check(h.copies == 0, "does not install symlinks")
  let empty = h.downloads.appendingPathComponent("empty.gguf")
  try Data().write(to: empty)
  try h.refusal(empty)
  try check(h.copies == 0, "empty input rejected before staging")
  let next = h.downloads.appendingPathComponent("模型 2.GGUF")
  let target = h.dir.appendingPathComponent(next.lastPathComponent)
  try incoming.write(to: next)
  for fault in [Harness.Fault.fullDisk, .truncated, .replacedSource] {
    h.fault = fault
    try h.refusal(next)
    try check(try fm.contentsOfDirectory(atPath: h.dir.path) == ["one.gguf"]
        && Data(contentsOf: existing) == original && Data(contentsOf: next) == incoming,
        "\(fault): no staging residue, old model and input intact")
  }
  h.fault = .none
  try h.run(next)
  try check(h.selected == target.path && Data(contentsOf: target) == incoming && Data(contentsOf: next) == incoming,
            "successful publication keeps original source")
  let race = h.downloads.appendingPathComponent("race.gguf")
  try incoming.write(to: race)
  h.fault = .competitor
  try h.refusal(race)
  try check(try Data(contentsOf: h.dir.appendingPathComponent("race.gguf")) == contender,
            "racing publication never overwrites a competing writer")
  try check(try Set(fm.contentsOfDirectory(atPath: h.dir.path)) == Set(["one.gguf", "模型 2.GGUF", "race.gguf"]),
            "no partial models or staging directories left")
}
do { try main() }
catch { print("FAIL isolate: \(error.localizedDescription)"); exit(1) }
'''


def main():
    bridge = Path(__file__).resolve().parents[2] / "macos_host/macos/Runner/MozeFrontendBridge.swift"
    with tempfile.TemporaryDirectory(prefix="moze-gguf-isolated-") as folder:
        work = Path(folder)
        source, binary = work / "main.swift", work / "test"
        source.write_text(harness(bridge.read_text()))
        subprocess.run(["xcrun", "swiftc", str(source), "-o", str(binary)], check=True)
        subprocess.run([str(binary), str(work)], check=True)


if __name__ == "__main__":
    main()

