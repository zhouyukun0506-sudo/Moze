#!/usr/bin/env python3
"""Exercise the production sizing and file staging code without any AppKit UI."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
window = (root / "macos_host/macos/Runner/MainFlutterWindow.swift").read_text()
bounds = window[window.index("enum MozeContentBounds {"):window.index("class MainFlutterWindow:")]
tests = """
let normal = CGSize(width: 1500, height: 900)
let nib = CGSize(width: 84, height: 1)
func limit(_ space: CGSize, _ original: CGSize = nib) -> CGSize? {
  MozeContentBounds.minimum(original: original, available: space)
}
precondition(limit(normal) == CGSize(width: 560, height: 420))
precondition(limit(normal, CGSize(width: 720, height: 600)) == CGSize(width: 720, height: 600))
precondition(limit(CGSize(width: 480, height: 320)) == CGSize(width: 480, height: 320))
precondition(limit(CGSize(width: 800, height: 375.5)) == CGSize(width: 560, height: 375.5))
precondition(limit(CGSize(width: 376, height: 900)) == CGSize(width: 376, height: 420))
precondition(limit(.zero) == nil)
precondition(limit(CGSize(width: -2, height: 1)) == nil)
precondition(limit(CGSize(width: CGFloat.nan, height: 440)) == nil)
precondition(limit(CGSize(width: 800, height: CGFloat.infinity)) == nil)
print("PASS: Mac window bounds, 9 cases; no GUI started")
"""
# Use the exact staging implementation. Exclude AppKit, Flutter channel dispatch,
# actual file selection, model calls and uploads. Tests use newly created files only.
drop = (root / "macos_host/macos/Runner/ChatAttachmentDrop.swift").read_text()
snapshot = drop[drop.index("final class ConfirmedChatDropFile"):drop.index("@MainActor")]
stage = drop[drop.index("  nonisolated private static func localFile"):]
exercise = r"""
let fm = FileManager.default
let fixture = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
precondition(fixture.lastPathComponent.hasPrefix("moze-desktop-"))
let original = fixture.appendingPathComponent("中文 1.txt")
let contents = Data("synthetic draft".utf8)
try contents.write(to: original)
let hard = fixture.appendingPathComponent("hard.txt")
let soft = fixture.appendingPathComponent("soft.txt")
try fm.linkItem(at: original, to: hard)
try fm.createSymbolicLink(at: soft, withDestinationURL: original)
let oversize = fixture.appendingPathComponent("large.bin")
precondition(fm.createFile(atPath: oversize.path, contents: nil))
let file = try FileHandle(forWritingTo: oversize)
try file.truncate(atOffset: 110 * 1024 * 1024 + 1)
try file.close()
func reject(_ urls: [URL]) {
  do {
    _ = try ChatAttachmentDrop.stage(urls)
    preconditionFailure("Expected invalid input")
  } catch ChatDropError.invalid {
  } catch {
    preconditionFailure("Unexpected staging error")
  }
}
reject([])
reject(Array(repeating: original, count: 9))
reject([original, original])
reject([original, hard])
reject([soft])
reject([fixture])
reject([oversize])
reject([URL(string: "https://example.invalid/fake")!])
reject([URL(string: "file://example.invalid/temp.txt")!])
reject([URL(string: original.absoluteString + "?query")!])
reject([URL(string: original.absoluteString + "#fragment")!])
func inspectSnapshot() throws -> URL {
  let files = try ChatAttachmentDrop.stage([original])
  precondition(files.count == 1)
  let copy = files[0].url
  precondition(copy.lastPathComponent == original.lastPathComponent && copy != original)
  let attr = try fm.attributesOfItem(atPath: copy.path)
  let parent = try fm.attributesOfItem(atPath: copy.deletingLastPathComponent().path)
  precondition(attr[.posixPermissions] as? Int == 0o600)
  precondition(parent[.posixPermissions] as? Int == 0o700)
  try Data("changed after staging".utf8).write(to: original)
  let saved = try Data(contentsOf: copy)
  precondition(saved == contents)
  return copy
}
let snapshotPath = try inspectSnapshot()
precondition(!fm.fileExists(atPath: snapshotPath.deletingLastPathComponent().path))
precondition(fm.fileExists(atPath: original.path))
print("PASS: native drop staging + cleanup, 11 rejected batches; no Finder, panel or upload")
"""
program = ("import Foundation\nimport CoreGraphics\nimport Darwin\n" + bounds + tests + snapshot
           + "@MainActor final class ChatAttachmentDrop {\n" + stage + "\n" + exercise)
with tempfile.TemporaryDirectory(prefix="moze-desktop-") as directory:
    fixture = str(Path(directory).resolve())
    # A canonical directory prevents the /var -> /private/var symlink from
    # invalidating the native O_NOFOLLOW_ANY path test.
    subprocess.run(["swift", "-"], text=True, input=program,
                   check=True, env={**os.environ, "TMPDIR": fixture}, cwd=fixture)
