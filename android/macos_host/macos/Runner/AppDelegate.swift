import Cocoa
import FlutterMacOS

// The release gate launches the signed candidate executable in an isolated
// directory. Return before creating NSApplication, user-state stores, Flutter
// or the Companion server. Normal launches use the original delegate entry.
@main
enum MozeLauncher {
  static func main() {
    if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--moze-build-probe-v1" {
      let bundle = Bundle.main
      let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
      let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
      print("moze-build-v1 " + (bundle.bundleIdentifier ?? "") + " " + version + " " + build)
      return
    }
    AppDelegate.main()
  }
}

class AppDelegate: FlutterAppDelegate {
  private var statusBarController: MozeStatusBarController?

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    statusBarController = MozeStatusBarController(appDelegate: self)
    let target = mainFlutterWindow ?? NSApp.windows.first(where: { $0 is MainFlutterWindow })
    if let controller = target?.contentViewController as? FlutterViewController {
      MozeDesktopTools.shared.install(controller) { [weak self] in
        self?.showMainWindow()
        guard let mode = self?.companionWindow else { return }
        if mode.status["compact"] as? Bool != true {
          mode.toggle()
        } else {
          mode.revealSurface()
        }
      }
    }
    if let menu = NSApp.windowsMenu, let mode = companionWindow {
      menu.insertItem(mode.menuItem(shortcut: true), at: min(2, menu.numberOfItems))
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return !MozeFrontendBridge.shared.isPhoneCompanionRunning() &&
      !UserDefaults.standard.bool(forKey: "moze.desktop.keepInMenuBar")
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      showMainWindow()
    }
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationWillTerminate(_ notification: Notification) {
    MozeDesktopTools.shared.shutdown()
    MozeFrontendBridge.shared.shutdown()
  }

  fileprivate var companionWindow: MozeCompanionWindow? {
    let target = mainFlutterWindow ?? NSApp.windows.first(where: { $0 is MainFlutterWindow })
    return (target as? MainFlutterWindow)?.companionWindow
  }

  func showMainWindow() {
    NSApp.activate(ignoringOtherApps: true)
    let target = mainFlutterWindow ?? NSApp.windows.first(where: { $0 is MainFlutterWindow })
    if let window = target {
      if window.isMiniaturized {
        window.deminiaturize(nil)
      }
      window.makeKeyAndOrderFront(nil)
    }
  }
}

/// Only the non-action header is custom drawn. Menu commands retain native
/// keyboard focus, tracking, VoiceOver navigation and pressed feedback.
private final class MozeMenuStatusHeader: NSView {
  private let label = NSTextField(labelWithString: "")
  private let badge = NSBox()
  init(text: String) {
    super.init(frame: NSRect(x: 0, y: 0, width: 268, height: 38))
    label.font = .systemFont(ofSize: 12, weight: .medium)
    label.textColor = .labelColor
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    badge.boxType = .custom
    badge.borderWidth = 0
    badge.contentViewMargins = .zero
    badge.cornerRadius = 12
    badge.fillColor = .controlAccentColor.withAlphaComponent(0.105)
    addSubview(badge)
    addSubview(label)
    update(text)
  }
  required init?(coder: NSCoder) { nil }

  func update(_ text: String) {
    label.stringValue = text
    label.setAccessibilityLabel(text)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let extent = min(max(bounds.width - 22, 0), ceil(label.intrinsicContentSize.width) + 20)
    badge.frame = NSRect(x: 11, y: 7, width: extent, height: 24)
    label.frame = NSRect(x: 21, y: 11, width: max(0, extent - 20), height: 16)
  }
}

private final class MozeStatusBarController: NSObject, NSMenuDelegate {
  private weak var appDelegate: AppDelegate?
  private let statusItem: NSStatusItem
  private let menu = NSMenu()
  private var cachedAddress: String?

  init(appDelegate: AppDelegate) {
    self.appDelegate = appDelegate
    self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    super.init()
    if let button = statusItem.button {
      if let image = NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: "Moze") {
        image.isTemplate = true
        button.image = image
      } else {
        button.title = "Moze"
      }
      button.toolTip = "Moze"
    }
    MozeDesktopTools.shared.didRefresh = { [weak self] text in
      self?.statusItem.button?.toolTip = "Moze · " + text
      guard let menu = self?.menu else { return }
      let header = menu.item(withTag: 501)
      header?.title = text
      (header?.view as? MozeMenuStatusHeader)?.update(text)
      // A task can finish while the user is tracking the menu. Do not
      // reorder targets under the mouse or send a stale selection.
      for item in menu.items where item.tag == 502 {
        if let handle = item.representedObject as? String {
          item.isEnabled = MozeDesktopTools.shared.currentHandles.contains(handle)
        }
      }
    }
    menu.delegate = self
    statusItem.menu = menu
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let snap = MozeFrontendBridge.shared.menuBarSnapshot()
    cachedAddress = snap.companionAddress

    let primary = NSMenuItem(title: MozeDesktopTools.shared.menuStatus, action: nil, keyEquivalent: "")
    primary.tag = 501
    primary.isEnabled = false
    primary.view = MozeMenuStatusHeader(text: primary.title)
    menu.addItem(primary)
    for (index, token) in MozeDesktopTools.shared.currentHandles.enumerated() {
      let item = NSMenuItem(title: "查看运行中的本机会话 " + String(index + 1),
                            action: #selector(handleRunning(_:)), keyEquivalent: "")
      item.representedObject = token
      item.tag = 502
      item.target = self
      item.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
      menu.addItem(item)
    }
    if !MozeDesktopTools.shared.currentHandles.isEmpty { menu.addItem(.separator()) }
    let newChat = NSMenuItem(title: "新建对话", action: #selector(handleNewChat), keyEquivalent: "")
    newChat.target = self
    newChat.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
    menu.addItem(newChat)
    menu.addItem(MozeDesktopTools.shared.shortcutMenu())
    let stay = NSMenuItem(title: "关闭窗口后常驻菜单栏", action: #selector(handleStay), keyEquivalent: "")
    stay.target = self
    stay.state = UserDefaults.standard.bool(forKey: "moze.desktop.keepInMenuBar") ? .on : .off
    menu.addItem(stay)
    menu.addItem(.separator())

    let serverItem = NSMenuItem(
      title: snap.serverRunning ? "Local Server: 127.0.0.1:\(snap.serverPort)" : "Local Server: Starting…",
      action: nil,
      keyEquivalent: ""
    )
    serverItem.isEnabled = false
    menu.addItem(serverItem)

    let companionTitle: String
    if snap.companionRunning {
      companionTitle = snap.companionAddress.map { "Phone Companion: \($0)" } ?? "Phone Companion: Active"
    } else {
      companionTitle = "Phone Companion: Off"
    }
    let companionItem = NSMenuItem(title: companionTitle, action: nil, keyEquivalent: "")
    companionItem.isEnabled = false
    menu.addItem(companionItem)

    let permsOk = snap.screenRecording && snap.accessibility
    let desktopTitle = snap.desktopRunning
      ? "Remote Desktop: :\(snap.desktopPort) (\(permsOk ? "Ready" : "Permissions Needed"))"
      : "Remote Desktop: Off"
    let desktopItem = NSMenuItem(title: desktopTitle, action: nil, keyEquivalent: "")
    desktopItem.isEnabled = false
    menu.addItem(desktopItem)

    menu.addItem(.separator())

    let showItem = NSMenuItem(title: "Show Moze Window", action: #selector(handleShowWindow), keyEquivalent: "")
    showItem.target = self
    menu.addItem(showItem)
    if let mode = appDelegate?.companionWindow {
      menu.addItem(mode.menuItem(shortcut: false))
    }

    let canPause = snap.companionRunning || UserDefaults.standard.bool(forKey: "moze.phoneAccess.enabled")
    let toggleTitle = canPause ? "暂停手机协同（本次运行）" : "启用手机协同"
    let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(handleTogglePhoneControl), keyEquivalent: "")
    toggleItem.target = self
    toggleItem.image = NSImage(systemSymbolName: canPause ? "pause.circle" : "play.circle",
                               accessibilityDescription: nil)
    menu.addItem(toggleItem)

    let copyItem = NSMenuItem(title: "Copy Companion Address", action: #selector(handleCopyAddress), keyEquivalent: "")
    copyItem.target = self
    copyItem.isEnabled = snap.companionAddress != nil
    menu.addItem(copyItem)

    let diagItem = NSMenuItem(title: "Export Diagnostics…", action: #selector(handleExportDiagnostics), keyEquivalent: "")
    diagItem.target = self
    menu.addItem(diagItem)

    menu.addItem(.separator())

    let quitItem = NSMenuItem(title: "Quit Moze", action: #selector(handleQuit), keyEquivalent: "q")
    quitItem.target = self
    menu.addItem(quitItem)
  }

  @objc private func handleRunning(_ sender: NSMenuItem) {
    guard let token = sender.representedObject as? String,
          MozeDesktopTools.shared.currentHandles.contains(token) else { return }
    appDelegate?.showMainWindow()
    MozeDesktopTools.shared.openRunning(token)
  }

  @objc private func handleNewChat() {
    appDelegate?.showMainWindow()
    MozeDesktopTools.shared.openNewChat()
  }

  @objc private func handleStay() {
    let key = "moze.desktop.keepInMenuBar"
    UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: key), forKey: key)
  }

  @objc private func handleShowWindow() {
    appDelegate?.showMainWindow()
  }

  @objc private func handleTogglePhoneControl() {
    MozeFrontendBridge.shared.togglePhoneAccessFromMenu()
  }

  @objc private func handleCopyAddress() {
    guard let address = cachedAddress else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("http://\(address)", forType: .string)
  }

  @objc private func handleExportDiagnostics() {
    MozeFrontendBridge.shared.triggerDiagnosticsExportFromMenu()
  }

  @objc private func handleQuit() {
    NSApp.terminate(nil)
  }
}
