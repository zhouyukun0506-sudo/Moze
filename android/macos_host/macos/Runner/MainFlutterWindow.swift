import Cocoa
import FlutterMacOS

// Sizes are Cocoa points. Preserve the nib's minimum on ordinary displays,
// but never require more than the current display can actually show.
enum MozeContentBounds {
  static func minimum(original: CGSize, available: CGSize, compact: Bool = false) -> CGSize? {
    guard available.width.isFinite, available.height.isFinite,
          available.width > 0, available.height > 0 else { return nil }
    // The 60pt collapsed rail leaves the composer at least 400pt.
    let floor: CGFloat = compact ? 460 : 560
    return CGSize(width: min(max(floor, original.width), available.width),
                  height: min(max(420, original.height), available.height))
  }

  // visibleFrame includes the title bar, excludes the menu bar and Dock,
  // and can have a negative origin on an external display.
  static func bounded(_ desired: CGRect, in usable: CGRect) -> CGRect? {
    guard [desired, usable].allSatisfy({ rect in
      rect.width > 0 && rect.height > 0 &&
        [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite)
    }) else { return nil }
    let width = min(desired.width, usable.width)
    let height = min(desired.height, usable.height)
    return CGRect(x: min(max(desired.minX, usable.minX), usable.maxX - width),
                  y: min(max(desired.minY, usable.minY), usable.maxY - height),
                  width: width, height: height)
  }

  static func corner(size: CGSize, in usable: CGRect) -> CGRect? {
    bounded(CGRect(x: usable.maxX - 16 - size.width,
                   y: usable.maxY - 16 - size.height,
                   width: size.width, height: size.height), in: usable)
  }
}

class MainFlutterWindow: NSWindow, NSDraggingDestination {
  private var attachmentDrop: ChatAttachmentDrop?
  private(set) lazy var companionWindow = MozeCompanionWindow(window: self)

  @objc private func screenChanged(_ notification: Notification) {
    updateContentMinimum()
  }

  private func updateContentMinimum() {
    guard let screen = screen ?? NSScreen.main else { return }
    companionWindow.updateMinimum(for: screen.visibleFrame)
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    attachmentDrop?.update(sender) ?? []
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    attachmentDrop?.update(sender) ?? []
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    attachmentDrop?.clearHover()
  }

  func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    attachmentDrop?.update(sender) == .copy
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    attachmentDrop?.perform(sender) ?? false
  }


  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.isReleasedWhenClosed = false
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    MozeFrontendBridge.shared.install(on: flutterViewController)

    super.awakeFromNib()
    mozeInstallSolidChrome()
    companionWindow.install(on: flutterViewController)
    updateContentMinimum()
    let notifications = NotificationCenter.default
    notifications.addObserver(self, selector: #selector(screenChanged(_:)),
                              name: NSWindow.didChangeScreenNotification, object: self)
    notifications.addObserver(self, selector: #selector(screenChanged(_:)),
                              name: NSApplication.didChangeScreenParametersNotification, object: nil)
    attachmentDrop = ChatAttachmentDrop(window: self, controller: flutterViewController)
    registerForDraggedTypes([.fileURL])
  }
}

// A floating presentation of the same window, not a second Flutter engine.
// All state is per window and in memory, including the pre-toggle geometry.
// No UserDefaults, workspace changes, global event monitors or data channels.
@MainActor
final class MozeCompanionWindow: NSObject, NSMenuItemValidation {
  private struct Saved {
    let frame: CGRect
    let level: NSWindow.Level
    let screen: NSScreen
  }
  private weak var window: NSWindow?
  private let originalMinimum: CGSize
  private var saved: Saved?
  private var channel: FlutterMethodChannel?
  private var changing = false
  private var fullScreenTransition = false

  init(window: NSWindow) {
    self.window = window
    originalMinimum = window.contentMinSize
    super.init()
    let center = NotificationCenter.default
    for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
      center.addObserver(self, selector: #selector(startFullScreenChange(_:)),
                         name: name, object: window)
    }
    for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
      center.addObserver(self, selector: #selector(endFullScreenChange(_:)),
                         name: name, object: window)
    }
    center.addObserver(self, selector: #selector(closeWindow(_:)),
                       name: NSWindow.willCloseNotification, object: window)
  }

  private var reason: String {
    guard let window else { return "closed" }
    if changing || window.inLiveResize { return "resizing" }
    if fullScreenTransition || window.styleMask.contains(.fullScreen) { return "fullscreen" }
    if window.attachedSheet != nil || window.isSheet { return "sheet" }
    if window.isMiniaturized || !window.isVisible { return "hidden" }
    if (window.tabbedWindows?.count ?? 1) > 1 { return "tabbed" }
    guard window.screen != nil || NSScreen.main != nil else { return "display" }
    return ""
  }

  var status: [String: Any] {
    let blocked = reason
    return ["compact": saved != nil, "available": blocked.isEmpty, "reason": blocked]
  }

  func install(on controller: FlutterViewController) {
    let channel = FlutterMethodChannel(name: "app.moze.macos/window",
                                        binaryMessenger: controller.engine.binaryMessenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else {
        reply(FlutterError(code: "closed", message: "Window closed", details: nil))
        return
      }
      switch call.method {
      case "compactStatus":
        reply(self.status)
      case "toggleCompact":
        guard self.toggle() else {
          reply(FlutterError(code: "window_unavailable", message: self.reason, details: self.status))
          return
        }
        reply(self.status)
      default: reply(FlutterMethodNotImplemented)
      }
    }
  }

  func updateMinimum(for usable: CGRect) {
    guard let window,
          let limit = MozeContentBounds.minimum(
            original: originalMinimum, available: window.contentRect(forFrameRect: usable).size,
            compact: saved != nil
          ), window.contentMinSize != limit else { return }
    window.contentMinSize = limit
  }

  @discardableResult
  func toggle() -> Bool {
    guard reason.isEmpty, let display = window?.screen ?? NSScreen.main else { return false }
    return transition(on: display)
  }

  private func transition(on display: NSScreen) -> Bool {
    guard let window, !changing else { return false }
    changing = true
    defer { changing = false }
    if saved != nil {
      restore()
      return true
    }
    let size = CGSize(width: max(480, originalMinimum.width),
                      height: max(560, originalMinimum.height))
    let outer = window.frameRect(forContentRect: CGRect(origin: .zero, size: size))
    guard let corner = MozeContentBounds.corner(size: outer.size, in: display.visibleFrame) else {
      return false
    }
    saved = Saved(frame: window.frame, level: window.level, screen: display)
    updateMinimum(for: display.visibleFrame)
    window.level = .floating
    // Avoid AppKit's blocking frame tween and its sequence of intermediate
    // Flutter surface reallocations. The existing split animates the rail.
    window.setFrame(corner, display: true, animate: false)
    revealSurface()
    return true
  }

  private func restore() {
    guard let window, let previous = saved else { return }
    saved = nil
    window.level = previous.level
    let display = NSScreen.screens.first { $0 == previous.screen } ?? window.screen ?? NSScreen.main
    guard let usable = display?.visibleFrame else { return }
    updateMinimum(for: usable)
    if let frame = MozeContentBounds.bounded(previous.frame, in: usable) {
      window.setFrame(frame, display: true, animate: false)
      revealSurface()
    }
  }

  /// Composite the existing content once after the geometry settles. The
  /// content's model opacity and native mouse coordinates never change.
  func revealSurface() {
    guard let layer = window?.contentView?.layer else { return }
    let key = "moze.compact.reveal"
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
          !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else {
      layer.removeAnimation(forKey: key)
      return
    }
    let from = layer.animation(forKey: key) == nil
      ? layer.opacity * 0.86 : (layer.presentation()?.opacity ?? layer.opacity)
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = from
    fade.toValue = layer.opacity
    fade.duration = 0.16
    fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
    layer.add(fade, forKey: key)
  }

  @objc private func closeWindow(_ notification: Notification) {
    restore()
    fullScreenTransition = false
  }

  @objc private func startFullScreenChange(_ notification: Notification) {
    fullScreenTransition = true
    // Do not leave a floating level on the full-screen Space.
    if let saved { window?.level = saved.level }
  }

  @objc private func endFullScreenChange(_ notification: Notification) {
    fullScreenTransition = false
    if saved != nil, window?.styleMask.contains(.fullScreen) == false {
      window?.level = .floating
    }
  }

  private var label: String {
    let zh = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    return saved == nil ? (zh ? "切换到伴随小窗" : "Use Floating Mini Window")
                        : (zh ? "恢复普通窗口" : "Restore Normal Window")
  }

  func menuItem(shortcut: Bool) -> NSMenuItem {
    let item = NSMenuItem(title: label, action: #selector(toggleFromMenu), keyEquivalent: shortcut ? "m" : "")
    if shortcut { item.keyEquivalentModifierMask = [.command, .shift] }
    item.target = self
    return item
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    menuItem.title = label
    return reason.isEmpty
  }

  @objc private func toggleFromMenu() { toggle() }
}


// The titlebar is outside Flutter's contentView. Let AppKit expose a solid
// window backing here, including when the sidebar draws behind the Flutter
// view. Leaving the window itself clear produces a fully transparent titlebar.
extension NSWindow {
  func mozeInstallSolidChrome() {
    backgroundColor = NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(srgbRed: 0.075, green: 0.075, blue: 0.085, alpha: 1)
      }
      return NSColor(srgbRed: 0.940, green: 0.934, blue: 0.944, alpha: 1)
    }
    titlebarAppearsTransparent = true // Show the solid backing instead of system vibrancy.
    titlebarSeparatorStyle = .none
  }
}
