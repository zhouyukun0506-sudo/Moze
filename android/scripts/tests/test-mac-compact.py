#!/usr/bin/env python3
"""Exercise production geometry + real, permanently ordered-out AppKit fixture.

Never launch a Flutter engine, a production application, or the Companion.
The only test extension supplies the display after checking that the public
entrypoint refuses to toggle on a hidden window. No visibility is faked.
"""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
mac = root / "macos_host/macos/Runner"
window = (mac / "MainFlutterWindow.swift").read_text()
bounds = window[window.index("enum MozeContentBounds {"):window.index("class MainFlutterWindow:")]
controller = window[window.index("@MainActor\nfinal class MozeCompanionWindow:"):]
test = r"""
extension MozeCompanionWindow {
  func simulatePresentation(_ display: NSScreen) -> Bool { transition(on: display) }
}
final class FixtureWindow: NSWindow {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(.out, relativeTo: 0)
  }
}

@main struct RunFixture {
@MainActor static func main() {
let display = CGRect(x: -1512, y: 88, width: 1496, height: 904)
let small = CGSize(width: 480, height: 588)
let corner = MozeContentBounds.corner(size: small, in: display)!
precondition(display.contains(corner))
precondition(corner.maxX == display.maxX - 16 && corner.maxY == display.maxY - 16)
precondition(MozeContentBounds.bounded(corner, in: display) == corner)
precondition(MozeContentBounds.bounded(CGRect(x: -25, y: 10, width: 1680, height: 1000),
                                      in: display) == display)
precondition(MozeContentBounds.corner(size: small, in: .zero) == nil)
precondition(MozeContentBounds.corner(size: CGSize(width: CGFloat.nan, height: 500),
                                     in: display) == nil)
precondition(MozeContentBounds.minimum(original: .zero, available: display.size, compact: true)
             == CGSize(width: 460, height: 420))
precondition(MozeContentBounds.minimum(original: CGSize(width: 610, height: 650),
                                      available: display.size, compact: true)
             == CGSize(width: 610, height: 650))
print("PASS: compact geometry, visible bounds and negative external display origins")
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
guard let screen = NSScreen.main else { fatalError("A display session is required for AppKit") }
let available = screen.visibleFrame
let frame = CGRect(x: available.minX + 20, y: available.minY + 20,
                   width: min(860, available.width - 50), height: min(640, available.height - 90))
let window = FixtureWindow(contentRect: frame, styleMask: [.titled, .resizable, .closable],
                           backing: .buffered, defer: true, screen: screen)
window.isRestorable = false
window.isReleasedWhenClosed = false
window.alphaValue = 0
window.ignoresMouseEvents = true
window.isExcludedFromWindowsMenu = true
window.setFrame(frame, display: false)
let mode = MozeCompanionWindow(window: window)
mode.updateMinimum(for: available)
let previous = window.frame
let oldMin = window.contentMinSize
let oldLevel = window.level
let oldView = window.contentView
let menu = mode.menuItem(shortcut: true)
precondition(menu.keyEquivalent == "m" && menu.keyEquivalentModifierMask == [.command,.shift])
precondition(!mode.toggle() && !mode.validateMenuItem(menu))
precondition(mode.status["reason"] as? String == "hidden" && !window.isVisible)
let originalTitle = menu.title
for _ in 0..<12 {
  precondition(mode.simulatePresentation(screen))
  precondition(window.level == .floating)
  precondition(mode.status["compact"] as? Bool == true)
  precondition(window.contentView === oldView && !window.isVisible)
  precondition(!mode.validateMenuItem(menu) && menu.title != originalTitle)
  precondition(available.insetBy(dx: -1, dy: -1).contains(window.frame))
  precondition(window.contentMinSize.width == min(460, available.width))
  precondition(mode.simulatePresentation(screen))
  precondition(window.level == oldLevel && window.frame == previous)
  precondition(mode.status["compact"] as? Bool == false)
  precondition(window.contentView === oldView && !window.isVisible)
  precondition(window.contentMinSize == oldMin)
}
precondition(mode.simulatePresentation(screen))
let notices = NotificationCenter.default
notices.post(name: NSWindow.willEnterFullScreenNotification, object: window)
precondition(mode.status["reason"] as? String == "fullscreen" && window.level == oldLevel)
notices.post(name: NSWindow.didExitFullScreenNotification, object: window)
precondition(window.level == .floating)
window.close()
precondition(window.level == oldLevel && mode.status["compact"] as? Bool == false)
precondition(!window.isVisible && app.windows.allSatisfy { !$0.isVisible })
print("PASS: 12 real AppKit frame/level round trips, same content view, close reset, hidden menu guard")
print("Synthetic fullscreen notifications only; no visible windows, Flutter engine or device")
}
}
"""
sdk = Path(os.environ.get("FLUTTER_ROOT", root.parent / "flutter-sdk"))
framework = next((sdk / "bin/cache/artifacts/engine").glob(
    "darwin-*-release/FlutterMacOS.xcframework/macos-*/FlutterMacOS.framework"
)).parent
with tempfile.TemporaryDirectory(prefix="moze-compact-") as temp:
    d = Path(temp).resolve()
    source = d / "main.swift"
    source.write_text("import Cocoa\nimport FlutterMacOS\n" + bounds + controller + test)
    program = d / "CompactFixture"
    subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "5", "-F", framework, "-Xlinker",
                    "-rpath", "-Xlinker", framework, source, "-o", program], check=True, cwd=d)
    subprocess.run([program], check=True, cwd=d, timeout=20,
                   env={"HOME": str(d), "CFFIXED_USER_HOME": str(d),
                        "TMPDIR": str(d), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"})
