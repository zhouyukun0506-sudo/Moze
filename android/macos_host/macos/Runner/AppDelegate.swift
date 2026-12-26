import Cocoa
import FlutterMacOS
import ServiceManagement
import UserNotifications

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
    if MozeLaunchParentPolicy.needsLaunchdRelaunch(
      arguments: CommandLine.arguments,
      parentPid: getppid(),
      environment: ProcessInfo.processInfo.environment,
      bundlePathExtension: Bundle.main.bundleURL.pathExtension,
      bundleIdentifier: Bundle.main.bundleIdentifier,
      isQaIsolated: MozeInstanceScope.isQaIsolated()
    ) {
      if MozeLaunchRelauncher.relaunchViaWorkspace() {
        exit(0)
      }
      NSLog("[MozeMac] LaunchServices relaunch failed; continuing direct launch")
    }
    // Same user + same product + same data directory is one instance. A
    // verified duplicate only wakes the original window; anything else fails
    // closed with a conflict notice and never starts a second UI/server.
    switch MozeInstanceRuntime.shared.start() {
    case .primary:
      AppDelegate.main()
    case .secondary:
      return
    case .conflict(let conflict):
      MozeInstanceAlert.show(conflict)
      exit(2)
    }
  }
}

enum MozeInstanceLaunchOutcome {
  case primary
  case secondary(ownerPid: Int32)
  case conflict(MozeInstanceConflict)
}

/// Glue between the pure instance guard and the running macOS app.
final class MozeInstanceRuntime {
  static let shared = MozeInstanceRuntime()
  private let lock = NSLock()
  private var guardInstance: MozeInstanceGuard?
  private var registry: MozeOwnedChildrenRegistry?
  private var outcome: MozeInstanceLaunchOutcome = .primary

  var isPrimary: Bool {
    lock.lock()
    defer { lock.unlock() }
    if case .primary = outcome { return guardInstance?.isPrimary == true }
    return false
  }

  var children: MozeOwnedChildrenRegistry? {
    lock.lock()
    defer { lock.unlock() }
    return registry
  }

  func start() -> MozeInstanceLaunchOutcome {
    let environment = ProcessInfo.processInfo.environment
    let product = Bundle.main.bundleIdentifier ?? "app.moze.macos"
    let scope: MozeInstanceScope
    do {
      scope = try MozeInstanceScope.resolve(environment: environment, product: product)
    } catch {
      let result = MozeInstanceLaunchOutcome.conflict(.invalidScope(error.localizedDescription))
      lock.lock(); outcome = result; lock.unlock()
      return result
    }
    guard let candidate = MozeInstanceGuard(scope: scope) else {
      let result = MozeInstanceLaunchOutcome.conflict(.invalidScope("unable to inspect current process"))
      lock.lock(); outcome = result; lock.unlock()
      return result
    }
    for attempt in 0..<2 {
      switch candidate.acquire() {
      case .primary(let previous):
        if let previous {
          NSLog("[MozeMac] instance lock took over leftover record pid=%d", Int(previous.pid))
        }
        lock.lock()
        guardInstance = candidate
        registry = MozeOwnedChildrenRegistry(scope: scope)
        outcome = .primary
        lock.unlock()
        NSLog("[MozeMac] single-instance primary pid=%d product=%@ scope=%@", Int(getpid()), product, scope.scopeHash)
        return .primary
      case .wakeExisting(let owner):
        if candidate.wakeExisting(owner: owner) {
          if let app = NSRunningApplication(processIdentifier: owner.pid) {
            app.activate(options: [.activateAllWindows])
          }
          NSLog("[MozeMac] woke existing instance pid=%d", Int(owner.pid))
          let result = MozeInstanceLaunchOutcome.secondary(ownerPid: owner.pid)
          lock.lock(); outcome = result; lock.unlock()
          return result
        }
        if attempt == 1 {
          let result = MozeInstanceLaunchOutcome.conflict(.ownerMismatch("verified owner vanished before wake"))
          lock.lock(); outcome = result; lock.unlock()
          return result
        }
      case .conflict(let conflict):
        let result = MozeInstanceLaunchOutcome.conflict(conflict)
        lock.lock(); outcome = result; lock.unlock()
        return result
      }
    }
    let result = MozeInstanceLaunchOutcome.conflict(.unreadableOwner)
    lock.lock(); outcome = result; lock.unlock()
    return result
  }

  func beginWatching(onActivate: @escaping () -> Void) {
    lock.lock()
    let guardInstance = guardInstance
    lock.unlock()
    guard guardInstance?.startWatching(onActivate: onActivate) == true else { return }
  }

  func shutdown() {
    lock.lock()
    let active = guardInstance
    guardInstance = nil
    registry = nil
    lock.unlock()
    active?.release()
  }
}

/// Conflict notice for an unverifiable lock holder. No process is signalled or
/// terminated; the person decides what holds the data folder.
enum MozeInstanceAlert {
  static func show(_ conflict: MozeInstanceConflict) {
    let zh = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    NSLog("[MozeMac] single-instance conflict: %@", String(describing: conflict))
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = zh ? "无法确认正在运行的 Moze 实例" : "Another Moze instance could not be verified"
    alert.informativeText = zh
      ? "此数据目录的实例锁由无法确认归属的进程持有。为避免影响其他程序，Moze 没有结束或通知任何进程。请手动检查或退出占用该目录的程序后重试。"
      : "The instance lock for this data folder is held by a process that does not match this Moze app and data folder. Moze did not close or signal any process. Check or quit the program using this folder, then try again."
    alert.addButton(withTitle: zh ? "退出" : "Quit")
    app.activate(ignoringOtherApps: true)
    alert.runModal()
  }
}

class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
  private var statusBarController: MozeStatusBarController?

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    if !MozeInstanceScope.isQaIsolated(),
       Bundle.main.bundleURL.pathExtension == "app",
       Bundle.main.bundleIdentifier != nil {
      UNUserNotificationCenter.current().delegate = self
    }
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
    MozeInstanceRuntime.shared.beginWatching { [weak self] in
      self?.showMainWindow()
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return !MozeFrontendBridge.shared.isPhoneCompanionRunning() &&
      !MozeDefaults.shared.bool(forKey: "moze.desktop.keepInMenuBar")
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    // Dock reopen always wakes the original main window: deminiaturize it,
    // make it key and bring it forward even if another panel is visible.
    showMainWindow()
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationWillTerminate(_ notification: Notification) {
    MozeDesktopTools.shared.shutdown()
    MozeFrontendBridge.shared.shutdown()
    MozeInstanceRuntime.shared.shutdown()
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

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let info = response.notification.request.content.userInfo
    showMainWindow()
    MozeFrontendBridge.shared.handleNotificationLaunch(info)
    completionHandler()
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
    stay.state = MozeDefaults.shared.bool(forKey: "moze.desktop.keepInMenuBar") ? .on : .off
    menu.addItem(stay)
    if #available(macOS 13.0, *) {
      let launchItem = NSMenuItem(title: "登录时自动启动 Moze", action: #selector(handleToggleLaunchAtLogin), keyEquivalent: "")
      launchItem.target = self
      launchItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
      menu.addItem(launchItem)
    }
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

    let canPause = snap.companionRunning || MozeDefaults.shared.bool(forKey: "moze.phoneAccess.enabled")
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
    MozeDefaults.shared.set(!MozeDefaults.shared.bool(forKey: key), forKey: key)
  }

  @objc private func handleToggleLaunchAtLogin() {
    guard #available(macOS 13.0, *) else { return }
    do {
      if SMAppService.mainApp.status == .enabled {
        try SMAppService.mainApp.unregister()
      } else {
        try SMAppService.mainApp.register()
      }
    } catch {
      NSLog("[MozeMac] Launch at login toggle failed: \(error.localizedDescription)")
    }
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
    NSPasteboard.general.setString("https://\(address)", forType: .string)
  }

  @objc private func handleExportDiagnostics() {
    MozeFrontendBridge.shared.triggerDiagnosticsExportFromMenu()
  }

  @objc private func handleQuit() {
    NSApp.terminate(nil)
  }
}


/// Re-opens this .app bundle via LaunchServices so `launchd` is the parent and
/// TCC sees Moze itself as the responsible process.
enum MozeLaunchRelauncher {
  static func relaunchViaWorkspace() -> Bool {
    let semaphore = DispatchSemaphore(value: 0)
    let stateLock = NSLock()
    var launched = false
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    configuration.addsToRecentItems = false
    var env = ProcessInfo.processInfo.environment
    env[MozeLaunchParentPolicy.relaunchMarker] = "1"
    configuration.environment = env
    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { app, error in
      stateLock.lock()
      launched = (app != nil && error == nil)
      stateLock.unlock()
      semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + 8.0) == .success else {
      NSLog("[MozeMac] LaunchServices openApplication timed out")
      return false
    }
    stateLock.lock()
    defer { stateLock.unlock() }
    return launched
  }
}
