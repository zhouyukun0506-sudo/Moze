import Cocoa
import Darwin
import FlutterMacOS

/// Only this source file can create a snapshot. The existing upload helper
/// opens a URL, so never pass it a path that the drag source can swap later.
final class ConfirmedChatDropFile: Sendable {
  let url: URL
  private let directory: URL

  fileprivate init(_ source: URL, descriptor: Int32, size: Int) throws {
    let fm = FileManager.default
    directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    url = directory.appendingPathComponent(source.lastPathComponent)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                           attributes: [.posixPermissions: 0o700])
    do {
      let out = open(url.path, O_CREAT | O_WRONLY | O_CLOEXEC | O_EXCL | O_NOFOLLOW, 0o600)
      guard out >= 0 else { throw ChatDropError.invalid }
      let writer = FileHandle(fileDescriptor: out, closeOnDealloc: true)
      defer { try? writer.close() }
      let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
      var remaining = size
      while remaining > 0 {
        guard let block = try reader.read(upToCount: min(remaining, 512 * 1024)),
              !block.isEmpty else { throw ChatDropError.invalid }
        try writer.write(contentsOf: block)
        remaining -= block.count
      }
      guard (try reader.read(upToCount: 1))?.isEmpty != false else { throw ChatDropError.invalid }
    } catch {
      try? fm.removeItem(at: directory)
      throw error
    }
  }

  deinit { try? FileManager.default.removeItem(at: directory) }
}

private enum ChatDropError: Error { case invalid }

/// All input originates from this window's NSDraggingInfo. No Flutter method
/// can specify a URL, file name, upload destination or authentication details.
@MainActor
final class ChatAttachmentDrop {
  private weak var window: NSWindow?
  private weak var controller: FlutterViewController?
  private let channel: FlutterMethodChannel
  private var serial: Int64 = 0
  private var rect: CGRect?
  private var hovering = false
  private var pending: String?
  private var phoneStaging = false

  init(window: NSWindow, controller: FlutterViewController) {
    self.window = window
    self.controller = controller
    channel = FlutterMethodChannel(name: "app.moze.macos/chat-attachment-drop",
                                   binaryMessenger: controller.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self, let args = call.arguments as? [String: Any],
            let token = args["token"] as? NSNumber else { reply(false); return }
      let id = token.int64Value
      switch call.method {
      case "arm":
        guard id > self.serial || (id == self.serial && self.rect != nil),
              let x = args["x"] as? Double, let y = args["y"] as? Double,
              let width = args["width"] as? Double, let height = args["height"] as? Double,
              [x, y, width, height].allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 100_000 }),
              width > 0, height > 0 else { reply(false); return }
        let stageForPhone = args["stageForPhone"] as? Bool == true
        guard id != self.serial || self.phoneStaging == stageForPhone else { reply(false); return }
        if id != self.serial { self.reset() }
        self.phoneStaging = stageForPhone
        self.serial = id
        self.rect = CGRect(x: x, y: y, width: width, height: height)
        reply(nil)
      case "disarm":
        guard self.serial == id else { reply(false); return }
        self.reset()
        reply(nil)
      default: reply(FlutterMethodNotImplemented)
      }
    }
  }

  private func reset() {
    rect = nil
    hovering = false
    pending = nil
    phoneStaging = false
  }

  private var visible: Bool {
    guard let window, let controller, window.contentViewController === controller,
          controller.view.window === window, !controller.view.isHiddenOrHasHiddenAncestor,
          window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
          window.isOnActiveSpace, window.occlusionState.contains(.visible) else { return false }
    return true
  }

  private func point(_ sender: NSDraggingInfo) -> CGPoint? {
    guard pending == nil, let rect, let window, let view = controller?.view,
          sender.draggingDestinationWindow === window,
          sender.draggingSourceOperationMask.contains(.copy), visible,
          sender.draggingPasteboard.availableType(from: [.fileURL]) != nil else { return nil }
    let p = view.convert(sender.draggingLocation, from: nil)
    let location = CGPoint(x: p.x - view.bounds.minX,
                           y: view.isFlipped ? p.y - view.bounds.minY : view.bounds.maxY - p.y)
    return view.visibleRect.contains(p) && rect.contains(location) ? location : nil
  }

  func update(_ sender: NSDraggingInfo) -> NSDragOperation {
    let active = point(sender) != nil
    if hovering != active {
      hovering = active
      channel.invokeMethod("hover", arguments: ["token": serial, "active": active])
    }
    return active ? .copy : []
  }

  func clearHover() {
    if hovering {
      hovering = false
      channel.invokeMethod("hover", arguments: ["token": serial, "active": false])
    }
  }

  func perform(_ sender: NSDraggingInfo) -> Bool {
    defer { clearHover() }
    guard let location = point(sender), let items = sender.draggingPasteboard.pasteboardItems,
          (1...(phoneStaging ? 1 : 8)).contains(items.count) else { return false }
    let sources = items.compactMap { item -> URL? in
      guard let raw = item.string(forType: .fileURL), let url = URL(string: raw),
            Self.localFile(url) else { return nil }
      return url
    }
    guard sources.count == items.count, Set(sources.map(\.path)).count == items.count else { return false }
    let stageForPhone = phoneStaging
    let request = UUID().uuidString
    pending = request
    channel.invokeMethod("authorize", arguments: [
      "token": serial, "request": request, "x": location.x, "y": location.y,
    ]) { [weak self] allowed in
      guard let self, self.pending == request else { return }
      guard allowed as? Bool == true, self.visible, let window = self.window,
            self.rect?.contains(location) == true else { self.finish(request, "cancel"); return }
      let zh = Locale.preferredLanguages.first?.hasPrefix("zh") == true
      let prompt = NSAlert()
      if stageForPhone {
        prompt.messageText = zh ? "将此文件暂存到手机工作区？" : "Stage this file for the phone workspace?"
        prompt.informativeText = sources[0].path + (zh ? "\n点上传后仍需手机确认。" : "\nUploading requires another click and phone approval.")
      } else {
        prompt.messageText = zh ? "将文件添加到当前草稿？" : "Add files to the current draft?"
        prompt.informativeText = sources.map(\.path).joined(separator: "\n")
      }
      prompt.addButton(withTitle: zh ? "添加" : "Add")
      prompt.addButton(withTitle: zh ? "取消" : "Cancel").keyEquivalent = "\u{1b}"
      prompt.beginSheetModal(for: window) { [weak self] choice in
        DispatchQueue.main.async {
          guard let self, self.pending == request else { return }
          // A Finder drag may start while this window is in the background.
          // The user must bring this app forward to confirm the native sheet.
          guard choice == .alertFirstButtonReturn, NSApp.isActive else {
            self.finish(request, "cancel"); return
          }
          self.authorized(request) {
            DispatchQueue.global(qos: .userInitiated).async {
              if stageForPhone {
                // This branch only stages the confirmed bytes. No upload to
                // the local chat service, no file path returned to Flutter.
                let item = try? Self.phoneItem(sources)
                DispatchQueue.main.async {
                  guard let item else { self.finish(request, "failure"); return }
                  self.authorized(request) { self.finish(request, "deliver", [item]) }
                }
                return
              }
              let batch = try? Self.stage(sources)
              DispatchQueue.main.async {
                guard let batch else { self.finish(request, "failure"); return }
                self.send(batch[...], uploaded: [], request: request)
              }
            }
          }
        }
      }
    }
    return true
  }

  private func authorized(_ request: String, run: @escaping () -> Void) {
    guard pending == request else { return }
    guard visible else { finish(request, "cancel"); return }
    channel.invokeMethod("recheck", arguments: ["token": serial, "request": request]) {
      [weak self] ok in
      guard let self, self.pending == request else { return }
      guard ok as? Bool == true, self.visible else { self.finish(request, "cancel"); return }
      run()
    }
  }

  private func send(_ files: ArraySlice<ConfirmedChatDropFile>,
                    uploaded: [[String: Any]], request: String) {
    authorized(request) {
      guard let next = files.first else {
        self.finish(request, "deliver", uploaded)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let item = try? MozeFrontendBridge.shared.attachConfirmedChatFile(next)
        DispatchQueue.main.async {
          guard let item else { self.finish(request, "failure"); return }
          self.send(files.dropFirst(), uploaded: uploaded + [item], request: request)
        }
      }
    }
  }

  private func finish(_ request: String, _ event: String, _ files: [[String: Any]] = []) {
    guard pending == request else { return }
    pending = nil
    channel.invokeMethod(event, arguments: ["token": serial, "request": request, "files": files])
  }

  nonisolated private static func localFile(_ url: URL) -> Bool {
    let host = url.host?.lowercased() ?? ""
    return url.isFileURL && (host.isEmpty || host == "localhost") &&
      url.user == nil && url.password == nil && url.port == nil &&
      url.query == nil && url.fragment == nil && url.path.hasPrefix("/") &&
      url.path.utf8.count <= 1024 && !url.pathComponents.contains("..") &&
      !url.lastPathComponent.isEmpty &&
      url.path.rangeOfCharacter(from: .controlCharacters) == nil &&
      url.path.rangeOfCharacter(from: CharacterSet(charactersIn: "\u{202A}"..."\u{202E}")) == nil
  }

  nonisolated private static func phoneItem(_ sources: [URL]) throws -> [String: String] {
    guard sources.count == 1, let snapshot = try stage(sources, limit: 256 * 1024).first else {
      throw ChatDropError.invalid
    }
    return try withExtendedLifetime(snapshot) {
      let data = try Data(contentsOf: snapshot.url)
      guard data.count <= 256 * 1024 else { throw ChatDropError.invalid }
      return ["name": snapshot.url.lastPathComponent, "data": data.base64EncodedString()]
    }
  }

  nonisolated fileprivate static func stage(_ urls: [URL], limit: Int64 = 110 * 1024 * 1024) throws -> [ConfirmedChatDropFile] {
    guard (1...8).contains(urls.count) else { throw ChatDropError.invalid }
    var remaining = limit
    var inodes = Set<String>()
    return try urls.map { url in
      guard localFile(url) else { throw ChatDropError.invalid }
      let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
      guard fd >= 0 else { throw ChatDropError.invalid }
      defer { close(fd) }
      var before = stat()
      guard fstat(fd, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
            before.st_size >= 0, before.st_size <= remaining,
            inodes.insert("\(before.st_dev):\(before.st_ino)").inserted,
            try url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile != true else {
        throw ChatDropError.invalid
      }
      remaining -= before.st_size
      let snapshot = try ConfirmedChatDropFile(url, descriptor: fd, size: Int(before.st_size))
      var after = stat()
      guard fstat(fd, &after) == 0, before.st_size == after.st_size,
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
            before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw ChatDropError.invalid }
      return snapshot
    }
  }
}
