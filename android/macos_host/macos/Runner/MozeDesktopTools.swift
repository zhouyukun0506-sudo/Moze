import Cocoa
import Carbon.HIToolbox
import FlutterMacOS

/// Target descriptors are process-local. Never put device grants or file
/// contents in command-line arguments, window titles, restoration or defaults.
struct MozeDesktopTarget {
  let fields: [String: String]
  let identity: String
  let title: String

  init?(_ raw: Any?) {
    guard let map = raw as? [String: String], let kind = map["kind"] else { return nil }
    var names = Set(["kind"])
    switch kind {
    case "chat":
      guard (map["botId"] == nil) != (map["groupId"] == nil) else { return nil }
      names.formUnion([map["botId"] == nil ? "groupId" : "botId", "threadId"])
      title = "Moze · 对话"
    case "phone":
      names.formUnion(["deviceId","botId","threadId","grantId"])
      title = "Moze · 手机对话"
    case "terminal":
      names.formUnion(["deviceId","sessionId","grantId"])
      title = "Moze · 手机终端"
    default: return nil
    }
    guard Set(map.keys) == names, map.values.allSatisfy({
      !$0.isEmpty && $0.utf8.count <= 256 &&
        $0.range(of: "^[A-Za-z0-9_.:@+-]+$", options: .regularExpression) != nil &&
        !$0.contains(where: { $0.isNewline })
    }) else { return nil }
    if kind != "chat" {
      guard let grant = map["grantId"], UUID(uuidString: grant) != nil else { return nil }
    }
    fields = map
    identity = ["kind","deviceId","botId","groupId","threadId","sessionId"].map { map[$0] ?? "" }.joined(separator: "|")
  }

  func matches(_ frame: [String: Any]) -> Bool {
    guard fields["kind"] == "chat", let thread = fields["threadId"] else { return false }
    guard let kind = frame["kind"] as? String,
          ["runtime", "message.patch", "message", "thread"].contains(kind) else { return false }
    let body = kind == "runtime" ? frame["event"] as? [String: Any] : frame
    guard let body, body["threadId"] as? String == thread else { return false }
    for item in [frame, body, frame["message"] as? [String: Any] ?? [:]] {
      for name in ["threadId", "botId", "groupId"] where item[name] != nil {
        guard let value = item[name] as? String, value.isEmpty || fields[name] == value else { return false }
      }
    }
    return true
  }
}

/// Even inside this process, a detached engine is a per-conversation client,
/// not a second copy of the main router. No settings, credentials, file tree,
/// route changes, arbitrary page events, other thread or terminal input.
final class MozeDetachedScope {
  private let target: MozeDesktopTarget
  private let lock = NSLock()
  private var tickets: [String: TimeInterval] = [:]
  private var leaseUntil: TimeInterval = 0
  private var live = true
  private var liveProgress = false

  init(target: MozeDesktopTarget) { self.target = target }

  func invalidate() {
    lock.lock(); defer { lock.unlock() }
    live = false
    liveProgress = false
    tickets.removeAll()
    leaseUntil = 0
  }

  private func scoped(_ args: [String: Any]) -> Bool {
    let fields = target.fields
    return args["threadId"] as? String == fields["threadId"] &&
      (args["botId"] as? String ?? "") == (fields["botId"] ?? "") &&
      (args["groupId"] as? String ?? "") == (fields["groupId"] ?? "")
  }

  func allows(_ method: String, args: [String: Any]) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard live else { return false }
    if method == "getLanguage" || method == "getAppearance" { return args.isEmpty }
    let f = target.fields
    if f["kind"] == "chat" {
      switch method {
      case "getActiveWorkspace", "getChatModels", "pickChatAttachments":
        return args.isEmpty
      case "getChatDraft", "saveChatDraft", "getChatAttachmentsDraft", "saveChatAttachmentsDraft":
        return scoped(args) && args["draftWorkspace"] as? String == "local"
      case "getChatSnapshot", "stopChat", "setChatModel", "setChatFusion":
        return scoped(args)
      case "sendChatMessage", "steerQueuedChatMessage":
        return scoped(args) && args["sendWorkspace"] as? String == "local"
      case "chatThreadAction":
        return scoped(args) && ["rename", "pin"].contains(args["action"] as? String ?? "")
      default:
        return false
      }
    }
    if method == "getPhoneAccessState" {
      return args.isEmpty || (args.count == 1 && args["pairingOnly"] as? Bool == true)
    }
    if method == "getPhoneRelayState" {
      return args.count == 1 && args["id"] as? String == f["deviceId"]
    }
    if method == "readRelayOutbox" || method == "writeRelayOutbox" {
      guard f["kind"] == "phone", let scope = args["scope"] as? [String: String],
            scope.count == 4, scope["deviceId"] == f["deviceId"], scope["botId"] == f["botId"],
            scope["threadId"] == f["threadId"], scope["grantId"] == f["grantId"] else { return false }
      if method == "writeRelayOutbox", args["value"] is NSNull { return true }
      return leaseUntil > ProcessInfo.processInfo.systemUptime
    }
    let now = ProcessInfo.processInfo.systemUptime
    guard leaseUntil > now else { return false }
    if method == "pickPhoneRelayFile" || method == "pastePhoneRelayClipboard" {
      return f["kind"] == "phone" && args.isEmpty
    }
    guard args["id"] as? String == f["deviceId"] else { return false }
    switch method {
    case "getPairedPhoneSnapshot":
      return f["kind"] == "phone" && args.count == 1
    case "requestPhoneRelay":
      guard let body = args["body"] as? [String: Any],
            let kind = args["kind"] as? String,
            args.keys.allSatisfy({ ["id","kind","body","grantId"].contains($0) }) else { return false }
      if f["kind"] == "terminal" {
        return kind == "terminal.read" && args["grantId"] as? String == f["grantId"] &&
          body.count == 1 && body["sessionId"] as? String == f["sessionId"]
      }
      // Photos/files keep the phone's separate foreground approval.
      if kind == "photo.recent" { return body.isEmpty && args["grantId"] == nil }
      guard scoped(body) else { return false }
      if kind == "chat.photo" || kind == "chat.file" { return args["grantId"] == nil }
      if kind == "chat.progress" || kind == "chat.stop" {
        let field = kind == "chat.stop" ? "runId" : "cursor"
        guard liveProgress, body.count == 3, args["grantId"] as? String == f["grantId"],
              let value = body[field] as? String else { return false }
        if field == "cursor" && value.isEmpty { return true }
        return value.utf8.count == 64 && value.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil
      }
      return ["chat.read","chat.anchor","chat.draft","chat.send","chat.attach"].contains(kind) &&
        args["grantId"] as? String == f["grantId"]
    case "readPhoneRelay":
      guard let ticket = args["requestId"] as? String, args.count == 2 else { return false }
      return (tickets[ticket] ?? 0) > now
    default:
      return false
    }
  }

  @discardableResult
  func record(_ method: String, value: Any?, args: [String: Any] = [:]) -> Any {
    lock.lock(); defer { lock.unlock() }
    guard live else { return NSNull() }
    guard var map = value as? [String: Any] else {
      if method == "getPhoneAccessState" || method == "getPhoneRelayState" {
        leaseUntil = 0; liveProgress = false; tickets.removeAll()
      }
      return value ?? NSNull()
    }
    let f = target.fields
    let now = ProcessInfo.processInfo.systemUptime
    switch method {
    case "getPhoneAccessState":
      let rows = (map["pairedPhones"] as? [[String: Any]] ?? []).filter {
        $0["id"] as? String == f["deviceId"] && $0["pending"] as? Bool != true
      }
      if rows.count != 1 || rows[0]["connected"] as? Bool != true || map["enabled"] as? Bool != true ||
         map["tls"] as? Bool != true || map["devicesUnreadable"] as? Bool == true {
        leaseUntil = 0; liveProgress = false; tickets.removeAll()
      }
      map = map.filter { ["supported","enabled","tls","devicesUnreadable"].contains($0.key) }
      map["pairedPhones"] = rows.map { $0.filter { ["name","id","connected"].contains($0.key) } }
    case "getPhoneRelayState":
      let expected = f["kind"] == "phone" ? "chat" : "terminal"
      let remaining = ((map["expiresAt"] as? NSNumber)?.doubleValue ?? 0) / 1000 - Date().timeIntervalSince1970
      guard map["v"] as? Int == 1, map["deviceId"] as? String == f["deviceId"],
            map["grantId"] as? String == f["grantId"], map["delegated"] as? Bool == true,
            map["connected"] as? Bool == true, let scopes = map["scopes"] as? [String],
            scopes.contains(expected), remaining > 0 else {
        leaseUntil = 0; liveProgress = false; tickets.removeAll()
        return ["v": 1, "deviceId": f["deviceId"] ?? "", "connected": map["connected"] as? Bool ?? false,
                "delegated": false] as [String: Any]
      }
      leaseUntil = now + min(remaining, 15)
      liveProgress = expected == "chat" && map["progress"] as? Bool == true
      if !liveProgress { map.removeValue(forKey: "progress") }
      map["scopes"] = [expected]
    case "getPairedPhoneSnapshot":
      guard leaseUntil > now, map["deviceId"] as? String == f["deviceId"] else { return NSNull() }
      map["rows"] = (map["rows"] as? [[String: Any]] ?? []).filter { row in
        (row["kind"] as? String == "bot" && row["id"] as? String == f["botId"]) ||
        (row["kind"] as? String == "thread" && row["botId"] as? String == f["botId"] &&
            row["id"] as? String == f["threadId"])
      }
    case "requestPhoneRelay":
      tickets = tickets.filter { $0.value > now }
      guard leaseUntil > now, let ticket = map["id"] as? String, UUID(uuidString: ticket) != nil,
            map["v"] as? Int == 1, tickets.count < 96 else { return NSNull() }
      tickets[ticket] = now + 90
    case "readPhoneRelay":
      // A 90s ticket window holds far more streaming frames than the bounded
      // receipt table. Retire terminal results immediately, keep pending reads.
      guard leaseUntil > now, args["id"] as? String == f["deviceId"],
            let ticket = args["requestId"] as? String, (tickets[ticket] ?? 0) > now else { return NSNull() }
      if map["status"] as? String != "pending" { tickets.removeValue(forKey: ticket) }
      if f["kind"] == "terminal", map["status"] as? String == "ok" {
        guard var body = map["body"] as? [String: Any], let rows = body["sessions"] as? [[String: Any]] else { return NSNull() }
        let session = rows.filter { $0["id"] as? String == f["sessionId"] }
        guard session.count == 1 else { return NSNull() }
        body["sessions"] = session
        map["body"] = body
      }
    case "getChatSnapshot":
      guard scoped(map) else { return NSNull() }
      let threads = (map["threads"] as? [[String: Any]] ?? []).filter { $0["threadId"] as? String == f["threadId"] }
      map["threads"] = threads
      if var owner = map["bot"] as? [String: Any] {
        owner["tasks"] = threads
        map["bot"] = owner
      }
    default: break
    }
    return map
  }
}

private final class MozeDetachedEvents: NSObject, FlutterStreamHandler {
  var emit: FlutterEventSink?
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    emit = events
    return nil
  }
  func onCancel(withArguments arguments: Any?) -> FlutterError? { emit = nil; return nil }
}

private final class MozeDetachedSession {
  let target: MozeDesktopTarget
  let scope: MozeDetachedScope
  let window: NSWindow
  let engine: FlutterEngine
  let channel: FlutterMethodChannel
  let events = MozeDetachedEvents()
  var closing = false
  var canClose = false
  var loaded = false

  init(target: MozeDesktopTarget, window: NSWindow, engine: FlutterEngine, channel: FlutterMethodChannel) {
    self.target = target
    scope = MozeDetachedScope(target: target)
    self.window = window
    self.engine = engine
    self.channel = channel
  }

  func dispose() {
    scope.invalidate()
    channel.setMethodCallHandler(nil)
    events.emit = nil
    window.contentViewController = nil
    engine.shutDownEngine()
  }
}

// Only the exact user-selected key chord is registered. No global event
// monitor, accessibility permission or passive observation of typed keys.
private final class MozeDeskShortcut {
  static let choices: [(String, UInt32, UInt32)] = [
    ("关闭", 0, 0),
    ("⌥ Space", UInt32(kVK_Space), UInt32(optionKey)),
    ("⌃⌥ Space", UInt32(kVK_Space), UInt32(controlKey | optionKey)),
    ("⌥⇧ M", UInt32(kVK_ANSI_M), UInt32(optionKey | shiftKey)),
    ("⌃⌥ M", UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey)),
  ]
  static let storage = "moze.desktop.quickWindowShortcut"
  static let signature: UInt32 = 0x4D5A3531
  private var ref: EventHotKeyRef?
  private var installed: EventHandlerRef?
  private(set) var selected = 0
  var trigger: (() -> Void)?
  var conflict = false

  @discardableResult
  func select(_ index: Int, persist: Bool = true) -> Bool {
    guard Self.choices.indices.contains(index) else { return false }
    if index != 0 && installed == nil {
      var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      let code = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
        guard let context, let event else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID()
        guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
              key.signature == MozeDeskShortcut.signature else { return OSStatus(eventNotHandledErr) }
        let owner = Unmanaged<MozeDeskShortcut>.fromOpaque(context).takeUnretainedValue()
        guard Int(key.id) == owner.selected, owner.selected > 0 else { return OSStatus(eventNotHandledErr) }
        DispatchQueue.main.async { [weak owner] in owner?.trigger?() }
        return noErr
      }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &installed)
      guard code == noErr else { conflict = true; return false }
    }
    if index != selected {
      var next: EventHotKeyRef?
      if index != 0 {
        let (_, key, modifiers) = Self.choices[index]
        let id = EventHotKeyID(signature: Self.signature, id: UInt32(index))
        guard RegisterEventHotKey(key, modifiers, id, GetApplicationEventTarget(), 0, &next) == noErr
        else { conflict = true; return false }
      }
      if let ref { UnregisterEventHotKey(ref) }
      self.ref = next
      selected = index
    }
    if persist { UserDefaults.standard.set(index, forKey: Self.storage) }
    conflict = false
    return true
  }

  func stop() {
    if let ref { UnregisterEventHotKey(ref) }
    if let installed { RemoveEventHandler(installed) }
    ref = nil; installed = nil; selected = 0; trigger = nil
  }
}

final class MozeDesktopTools: NSObject, NSWindowDelegate {
  static let shared = MozeDesktopTools()
  private static let channelName = "app.moze.macos/productivity"
  private var primary: FlutterMethodChannel?
  private weak var mainWindow: NSWindow?
  private var sessions = [String: MozeDetachedSession]()
  private let shortcut = MozeDeskShortcut()
  private let files = DispatchQueue(label: "app.moze.directory.review", qos: .utility)
  private var history: MozeDirectoryHistory? // files queue only
  private var status = "正在核对主核"
  private var statusTime: TimeInterval = 0
  private static let compareWidthKey = "moze.desktop.comparePanePoints"
  private var runningHandles = [String]()
  private var fresh: Bool {
    let age = ProcessInfo.processInfo.systemUptime - statusTime
    return age >= 0 && age < 20 && statusTime > 0
  }
  var currentHandles: [String] { fresh ? runningHandles : [] }
  func openRunning(_ token: String) {
    guard currentHandles.contains(token) else { return }
    primary?.invokeMethod("openRunning", arguments: token)
  }
  var didRefresh: ((String) -> Void)?
  var menuStatus: String {
    fresh ? status : "主核状态待刷新"
  }

  func install(_ controller: FlutterViewController, activateQuickWindow: @escaping () -> Void) {
    mainWindow = controller.view.window
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: controller.engine.binaryMessenger)
    primary = channel
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self, call.method == "desktopCommand", let args = call.arguments as? [String: Any],
            let action = args["action"] as? String else { reply(FlutterMethodNotImplemented); return }
      switch action {
      case "open":
        guard let target = MozeDesktopTarget(args["target"]) else { reply(false); return }
        reply(self.open(target))
      case "windows":
        reply(Array(self.sessions.keys))
      case "readCompareWidth":
        let value = UserDefaults.standard.double(forKey: Self.compareWidthKey)
        reply(value.isFinite && (350...740).contains(value) ? value : 0.0)
      case "writeCompareWidth":
        guard let value = args["width"] as? Double, value.isFinite,
              value == 0 || (350...740).contains(value) else { reply(false); return }
        if value == 0 {
          UserDefaults.standard.removeObject(forKey: Self.compareWidthKey)
        } else {
          UserDefaults.standard.set(value, forKey: Self.compareWidthKey)
        }
        reply(true)
      case "status":
        let states = ["phoneOnline":"手机在线", "phoneUnpaired":"手机未配对", "phoneOffline":"手机未联机",
                      "phoneLocked":"手机待授权", "localOnline":"电脑在线", "localOffline":"电脑未就绪",
                      "unknown":"主核状态未知"]
        guard let state = args["state"] as? String, let label = states[state] else { reply(false); return }
        var suffix = ""
        self.runningHandles = []
        if let count = args["running"] as? Int, (0...100000).contains(count) {
          suffix = " · 本机运行中 " + String(count)
          // Never retain a task's body, title, model, device ID or access
          // grant here. Flutter also rechecks ownership after saving edits.
          let items = args["tasks"] as? [[String: Any]] ?? []
          for record in items.prefix(min(count, 4)) {
            guard let handle = record["handle"] as? String,
                  (5...24).contains(handle.utf8.count), handle.hasPrefix("run-"),
                  handle.utf8.dropFirst(4).allSatisfy({ (48...57).contains($0) }),
                  !self.runningHandles.contains(handle) else { continue }
            self.runningHandles.append(handle)
          }
        }
        self.statusTime = ProcessInfo.processInfo.systemUptime
        self.status = label + suffix
        self.didRefresh?(self.status)
        reply(true)
      case "choose":
        self.selectFolder(reply)
      case "refresh","preview","release","save","revert":
        self.handleFile(action, args, reply)
      default: reply(FlutterMethodNotImplemented)
      }
    }
    shortcut.trigger = activateQuickWindow
    shortcut.select(UserDefaults.standard.integer(forKey: MozeDeskShortcut.storage), persist: false)
  }

  func openNewChat() { primary?.invokeMethod("newChat", arguments: nil) }

  func shortcutMenu() -> NSMenuItem {
    let parent = NSMenuItem(title: shortcut.conflict ? "伴随小窗快捷键 · 已占用" : "伴随小窗快捷键", action: nil, keyEquivalent: "")
    let submenu = NSMenu()
    for (index, preset) in MozeDeskShortcut.choices.enumerated() {
      let item = NSMenuItem(title: preset.0, action: #selector(selectShortcut(_:)), keyEquivalent: "")
      item.target = self
      item.tag = index
      item.state = index == shortcut.selected ? .on : .off
      submenu.addItem(item)
    }
    parent.submenu = submenu
    return parent
  }

  @objc private func selectShortcut(_ sender: NSMenuItem) {
    if !shortcut.select(sender.tag) {
      let alert = NSAlert()
      alert.messageText = "这个快捷键已被占用"
      alert.informativeText = "请选择其他组合。"
      alert.runModal()
    }
  }

  private func open(_ target: MozeDesktopTarget) -> Bool {
    if let prior = sessions[target.identity] {
      guard prior.target.fields == target.fields, !prior.closing else { return false }
      prior.window.deminiaturize(nil)
      prior.window.makeKeyAndOrderFront(nil)
      return true
    }
    guard sessions.count < 4 else { return false }
    let engine = FlutterEngine(name: "MozeDetached-" + UUID().uuidString, project: nil, allowHeadlessExecution: true)
    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 660),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
    window.title = target.title
    // The Flutter toolbar sits below the traffic-light hit regions. Keep
    // the Window menu and VoiceOver title; don't repeat it above the strip.
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.toolbarStyle = .unifiedCompact
    window.backgroundColor = .windowBackgroundColor
    window.hasShadow = true
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.tabbingMode = .disallowed
    window.contentMinSize = NSSize(width: 416, height: 380)
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: engine.binaryMessenger)
    let session = MozeDetachedSession(target: target, window: window, engine: engine, channel: channel)
    sessions[target.identity] = session
    channel.setMethodCallHandler { [weak session] call, reply in
      guard let session, call.method == "desktopCommand", let args = call.arguments as? [String: Any]
      else { reply(FlutterMethodNotImplemented); return }
      switch args["action"] as? String {
      case "target":
        session.loaded = true
        reply(session.target.fields)
      case "pin":
        guard let enable = args["enabled"] as? Bool, !session.closing else { reply(false); return }
        let level: NSWindow.Level = enable ? .floating : .normal
        session.window.level = level
        session.window.invalidateShadow()
        reply(session.window.level == level)
      case "close":
        reply(true)
        DispatchQueue.main.async { session.window.performClose(nil) }
      default: reply(FlutterMethodNotImplemented)
      }
    }
    // Install before running the entry point. The child must never launch
    // another server, install a second SSE consumer or replace the main sink.
    RegisterGeneratedPlugins(registry: controller)
    MozeFrontendBridge.shared.install(on: controller, detached: true, scope: session.scope)
    FlutterEventChannel(name: "com.openmausbot.android/frontend/chat-events",
                        binaryMessenger: engine.binaryMessenger).setStreamHandler(session.events)
    guard engine.run(withEntrypoint: "mozeDetachedMain") else {
      sessions.removeValue(forKey: target.identity)
      session.dispose()
      return false
    }
    window.delegate = self
    window.contentViewController = controller
    window.center()
    if let display = mainWindow?.screen ?? NSScreen.main {
      let visible = display.visibleFrame, offset = CGFloat((sessions.count - 1) * 18)
      var frame = window.frame
      frame.origin = CGPoint(x: visible.midX - frame.width / 2 + offset, y: visible.midY - frame.height / 2 - offset)
      if let safe = MozeContentBounds.bounded(frame, in: visible) { window.setFrame(safe, display: false) }
    }
    window.makeKeyAndOrderFront(nil)
    return true
  }

  func relay(_ event: [String: Any]) {
    for session in sessions.values where !session.closing && session.target.matches(event) {
      session.events.emit?(event)
    }
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let session = sessions.values.first(where: { $0.window === sender }),
          session.loaded, !session.canClose else { return true }
    if session.closing { return false }
    session.closing = true
    session.channel.invokeMethod("prepareClose", arguments: nil) { [weak session] result in
      guard let session, session.closing else { return }
      session.closing = false
      if result as? Bool == true { session.canClose = true; session.window.performClose(nil) }
    }
    return false
  }

  func windowWillClose(_ notification: Notification) {
    guard let sender = notification.object as? NSWindow,
          let session = sessions.values.first(where: { $0.window === sender }) else { return }
    sessions.removeValue(forKey: session.target.identity)
    sender.delegate = nil
    primary?.invokeMethod("windowClosed", arguments: session.target.identity)
    DispatchQueue.main.async { session.dispose() }
  }

  func shutdown() {
    shortcut.stop()
    primary?.setMethodCallHandler(nil)
    primary = nil
    for session in sessions.values {
      session.window.delegate = nil
      session.dispose()
    }
    sessions.removeAll()
    files.async { self.history = nil }
  }

  private func selectFolder(_ reply: @escaping FlutterResult) {
    guard let window = mainWindow, window.attachedSheet == nil else { reply(false); return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = false
    panel.prompt = "绑定目录"
    panel.message = "仅在本机对比可读源码与文本。最多四层子目录、128 个文件，每个 256 KiB；关闭面板后清除基线。"
    panel.beginSheetModal(for: window) { response in
      guard response == .OK, let url = panel.url else { reply(nil); return }
      self.files.async {
        do {
          let history = try MozeDirectoryHistory(url: url)
          let result = try history.listing()
          self.history = history
          DispatchQueue.main.async { reply(result) }
        } catch {
          DispatchQueue.main.async { reply(Self.fileFailure(error)) }
        }
      }
    }
  }

  private static func fileFailure(_ error: Error) -> FlutterError {
    let message: String
    switch error {
    case MozeDirectoryHistory.Failure.changed: message = "文件已变化，请刷新并重新预览。"
    case MozeDirectoryHistory.Failure.limit: message = "仅支持 256 KiB 以内的纯文本。"
    case MozeDirectoryHistory.Failure.stale: message = "预览已过期，请重新绑定或刷新。"
    case MozeDirectoryHistory.Failure.rescued: message = "检测到并发写入，已保留 .moze-review- 恢复文件，请检查原目录。"
    default: message = "文件不可用，请检查路径和读写权限。"
    }
    return FlutterError(code: "directory_review", message: message, details: nil)
  }

  private func handleFile(_ action: String, _ args: [String: Any], _ reply: @escaping FlutterResult) {
    files.async {
      do {
        guard let h = self.history, args["binding"] as? String == h.token else { throw MozeDirectoryHistory.Failure.stale }
        let id = args["id"] as? String ?? ""
        let result: Any
        switch action {
        case "release":
          self.history = nil; result = true
        case "refresh":
          result = try h.listing()
        case "preview":
          result = try h.preview(id: id)
        default:
          let receipt = args["review"] as? String ?? ""
          let edit = args["edited"] as? String
          guard action == "save" ? edit != nil : edit == nil,
                let file = h.reviewedName(id: id, receipt: receipt)
          else { throw MozeDirectoryHistory.Failure.stale }
          DispatchQueue.main.async { [weak h] in
            guard let h, let window = self.mainWindow, window.attachedSheet == nil else { reply(false); return }
            let alert = NSAlert()
            alert.messageText = action == "save" ? "写入本机文件？" : "回退到绑定时的内容？"
            alert.informativeText = file
            alert.alertStyle = .warning
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: action == "save" ? "保存" : "回退")
            alert.beginSheetModal(for: window) { response in
              guard response == .alertSecondButtonReturn else { reply(false); return }
              self.files.async {
                do {
                  guard self.history === h else { throw MozeDirectoryHistory.Failure.stale }
                  try h.apply(id: id, receipt: receipt, edited: edit)
                  DispatchQueue.main.async { reply(true) }
                } catch { DispatchQueue.main.async { reply(Self.fileFailure(error)) } }
              }
            }
          }
          return
        }
        DispatchQueue.main.async { reply(result) }
      } catch { DispatchQueue.main.async { reply(Self.fileFailure(error)) } }
    }
  }
}
