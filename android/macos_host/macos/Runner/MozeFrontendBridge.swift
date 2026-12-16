import Cocoa
import CoreImage
import CryptoKit
import CoreImage.CIFilterBuiltins
import FlutterMacOS
import Security
import UniformTypeIdentifiers
import Darwin
import Network
import ScreenCaptureKit
import ImageIO
import ApplicationServices
import CoreMedia
import VideoToolbox
import PDFKit
import WebKit

/// The phone relay accepts one small attachment. Screenshots arrive from macOS
/// as files or as several pasteboard representations (PNG/TIFF/JPEG/…), and
/// may be larger than the relay limit. Keep the original bytes when they are a
/// supported image that fits; otherwise re-encode a JPEG/PNG that does.
private enum MozePhoneRelayClipboard {
  struct Payload {
    let name: String
    let data: Data
  }

  struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  static let limit = 262_144
  private static let readLimit = 64 * 1024 * 1024
  private static let supportedImageTypes: [UTType] = [.png, .jpeg, .gif, .webP]
  private static let scales: [CGFloat] = [1, 0.8, 0.64, 0.5, 0.4, 0.32, 0.25, 0.2]
  private static let jpegQualities: [CGFloat] = [0.82, 0.7, 0.58, 0.45]

  static func fromPasteboard(_ board: NSPasteboard = .general) throws -> Payload? {
    let urls =
      (board.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
      ) as? [URL]) ?? []
    if !urls.isEmpty {
      // Prefer an image file when the pasteboard also exposes a generic file
      // or its own raster representations.
      let selected =
        urls.first(where: {
          UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true
        }) ?? urls[0]
      return try readFile(selected)
    }
    var sawImageData = false
    for type in pasteboardImageTypes() {
      guard let data = board.data(forType: type) else { continue }
      sawImageData = true
      if let payload = try? prepareImage(data, name: screenshotStem(), limit: limit) {
        return payload
      }
    }
    if sawImageData { throw Failure(message: "This clipboard image could not be read.") }
    return nil
  }

  static func readFile(_ url: URL) throws -> Payload {
    let accessed = url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    let name = url.lastPathComponent
    let image = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    let cap = image ? readLimit : limit
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Failure(message: "Cannot read this file.") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var stats = stat()
    guard fstat(fd, &stats) == 0, (stats.st_mode & S_IFMT) == S_IFREG,
      stats.st_size >= 0, stats.st_size <= Int64(cap),
      let data = try? handle.read(upToCount: cap + 1), data.count == Int(stats.st_size)
    else { throw Failure(message: "Choose a regular image or file up to 256 KiB.") }
    if image {
      return try prepareImage(data, name: name, limit: limit)
    }
    guard isSendableName(name), data.count <= limit else {
      throw Failure(message: "Choose a regular image or file up to 256 KiB.")
    }
    return Payload(name: name, data: data)
  }

  private static func pasteboardImageTypes() -> [NSPasteboard.PasteboardType] {
    var types: [NSPasteboard.PasteboardType] = [.png, .tiff]
    for type in [
      UTType.jpeg, .gif, .webP, .heic, .bmp, .tiff, .png,
    ] {
      let identifier = NSPasteboard.PasteboardType(type.identifier)
      if !types.contains(identifier) { types.append(identifier) }
    }
    return types
  }

  private static func prepareImage(_ data: Data, name: String, limit: Int) throws -> Payload {
    guard data.count <= readLimit,
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let identifier = CGImageSourceGetType(source) as String?,
      let type = UTType(identifier), type.conforms(to: .image)
    else { throw Failure(message: "This clipboard image could not be read.") }
    let originalExtension = (name as NSString).pathExtension
    let extensionName: String
    if !originalExtension.isEmpty,
      let originalType = UTType(filenameExtension: originalExtension),
      originalType.conforms(to: type)
    {
      extensionName = originalExtension.lowercased()
    } else {
      extensionName = type.preferredFilenameExtension ?? "png"
    }
    let stem = baseStem(name)
    if supportedImageTypes.contains(where: { type.conforms(to: $0) }), data.count <= limit {
      return Payload(name: "\(stem).\(extensionName)", data: data)
    }
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      throw Failure(message: "This clipboard image could not be read.")
    }
    let alpha = hasAlpha(image)
    if alpha {
      for scale in scales {
        guard let resized = resizedImage(image, scale: scale, flatten: false),
          let output = encode(resized, type: .png), output.count <= limit
        else { continue }
        return Payload(name: "\(stem).png", data: output)
      }
    }
    for scale in scales {
      for quality in jpegQualities {
        guard let resized = resizedImage(image, scale: scale, flatten: true),
          let output = encode(resized, type: .jpeg, quality: quality), output.count <= limit
        else { continue }
        return Payload(name: "\(stem).jpg", data: output)
      }
    }
    throw Failure(message: "This image could not be made small enough to attach.")
  }

  private static func hasAlpha(_ image: CGImage) -> Bool {
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: return false
    default: return true
    }
  }

  private static func resizedImage(
    _ image: CGImage, scale: CGFloat, flatten: Bool
  ) -> CGImage? {
    if scale == 1, !flatten { return image }
    let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
    let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    if flatten {
      context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }

  private static func encode(
    _ image: CGImage, type: UTType, quality: CGFloat? = nil
  ) -> Data? {
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output as CFMutableData, type.identifier as CFString, 1, nil)
    else { return nil }
    var properties: [CFString: Any] = [:]
    if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return output as Data
  }

  private static func screenshotStem() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    return "Screenshot \(formatter.string(from: Date()))"
  }

  private static func baseStem(_ name: String) -> String {
    var stem = (name as NSString).deletingPathExtension
    let forbidden = CharacterSet(charactersIn: "/\\<>:\"|?*")
      .union(.controlCharacters)
      .union(.newlines)
    stem = stem.components(separatedBy: forbidden).filter { !$0.isEmpty }.joined(separator: "-")
    stem = stem.replacingOccurrences(
      of: #"[\p{Cf}\p{Zl}\p{Zp}]"#, with: "-", options: .regularExpression)
    stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
    while stem.hasPrefix(".") { stem.removeFirst() }
    stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
    if stem.isEmpty || stem == "." || stem == ".." { stem = "Screenshot" }
    while (stem.utf16.count > 150 || stem.utf8.count > 190) && !stem.isEmpty {
      stem.removeLast()
    }
    return stem.isEmpty ? "Screenshot" : stem
  }

  private static func isSendableName(_ name: String) -> Bool {
    return !name.isEmpty && !name.hasPrefix(".") && name != "." && name != ".." &&
      name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
      name.utf16.count <= 180 && name.utf8.count <= 220 &&
      name.rangeOfCharacter(from: .controlCharacters) == nil &&
      name.rangeOfCharacter(from: CharacterSet(charactersIn: "<>\"")) == nil &&
      name.range(of: #"[\p{Cf}\p{Zl}\p{Zp}]"#, options: .regularExpression) == nil &&
      !name.contains("/") && !name.contains("\\")
  }
}

/// Native WKWebView factory for inline interactive IUI/app HTML frames on macOS.
private final class MozeAppFrameFactory: NSObject, FlutterPlatformViewFactory {
  func createArgsCodec() -> (any FlutterMessageCodec & NSObjectProtocol)? {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    let payload = args as? [String: Any]
    let html = payload?["html"] as? String ?? ""
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.defaultWebpagePreferences.allowsContentJavaScript = true
    let webView = WKWebView(frame: .zero, configuration: config)
    webView.setValue(false, forKey: "drawsBackground")
    if !html.isEmpty {
      webView.loadHTMLString(html, baseURL: nil)
    }
    return webView
  }
}

// A private control token must remain on its original loopback endpoint.
private final class MozeReceiptRedirectGuard: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

/// macOS adapter for the shared Flutter frontend. The workspace lives under
/// Application Support; it never opens the old Electron or Android databases.
final class MozeFrontendBridge: NSObject, FlutterStreamHandler, URLSessionDataDelegate {
  private enum BridgeError: Error {
    case notImplemented
  }

  static let shared = MozeFrontendBridge()
  private var localPort: UInt16 = 18889
  private var baseURL: URL { URL(string: "http://127.0.0.1:\(localPort)")! }
  private var server: Process?
  private var companionProcess: Process?
  private var companionPort: UInt16 = 18_890
  private var controlPort: UInt16 = 18_891
  private var companionControlToken: String?
  private var pairingTokenByOfferID: [String: String] = [:]
  private var streamTask: URLSessionDataTask?
  private var streamBuffer = Data()
  private var eventSink: FlutterEventSink?
  private let backupVisit501 = MozeBackupVisit()
  private var exportedBackupURL: URL?
  private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
  // Keep finite REST calls off the long-lived SSE delegate session so a live
  // event stream can never serialize or stall cold-start snapshot requests.
  private let requestSession = URLSession(configuration: .ephemeral)
  // Long-held receipts must not consume the control/state/request connection
  // pool or occupy a GCD worker per waiting chat, file pane and terminal.
  private let receiptSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpMaximumConnectionsPerHost = 16
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForResource = 4.6
    return URLSession(configuration: configuration, delegate: MozeReceiptRedirectGuard(), delegateQueue: nil)
  }()
  private var receiptCount = 0
  private let serverLock = NSLock()
  private let companionLock = NSLock()
  private let tokenLock = NSLock()
  // The local harness is owned by this process. Keep its scoped session in
  // memory only; startup must never prompt for or write the user's Keychain.
  private var localSessionToken: String?
  private var localSessionID: String?
  private var serverStarting = false
  private var companionStarting = false
  private let desktopLock = NSLock()
  private var rustdeskIDCache: (id: String?, readAt: Date)?
  private var desktopServer: MozeDesktopServer?
  private var desktopPort: UInt16 = 19_030
  private var desktopToken: String?
  private var cachedCompanionAddress: String?
  private var runtimeVersion: String {
    let info = Bundle.main.infoDictionary ?? [:]
    let version = info["CFBundleShortVersionString"] as? String ?? "0.1.198"
    let build = info["CFBundleVersion"] as? String ?? "2"
    return "\(version)+mac.\(build)"
  }

  private let localLlmLock = NSLock()
  private var localLlmProcess: Process?
  private var localLlmActiveModelPath: String?
  private var localLlmLastError: String?

  func isPhoneCompanionRunning() -> Bool {
    companionLock.lock()
    let running = companionProcess?.isRunning == true
    companionLock.unlock()
    return running || UserDefaults.standard.bool(forKey: "moze.phoneAccess.enabled")
  }

  func menuBarSnapshot() -> (
    serverRunning: Bool,
    serverPort: UInt16,
    companionRunning: Bool,
    companionAddress: String?,
    desktopRunning: Bool,
    desktopPort: UInt16,
    screenRecording: Bool,
    accessibility: Bool
  ) {
    serverLock.lock()
    let srvRunning = server?.isRunning == true
    let srvPort = localPort
    serverLock.unlock()

    companionLock.lock()
    let compRunning = companionProcess?.isRunning == true
    let compAddr = cachedCompanionAddress
    companionLock.unlock()

    desktopLock.lock()
    let deskRunning = desktopServer != nil
    let deskPort = desktopPort
    desktopLock.unlock()

    return (
      serverRunning: srvRunning,
      serverPort: srvPort,
      companionRunning: compRunning,
      companionAddress: compAddr,
      desktopRunning: deskRunning,
      desktopPort: deskPort,
      screenRecording: CGPreflightScreenCaptureAccess(),
      accessibility: AXIsProcessTrusted()
    )
  }

  @discardableResult
  func togglePhoneAccessFromMenu() -> Bool {
    companionLock.lock()
    let currentlyRunning = companionProcess?.isRunning == true
    companionLock.unlock()
    let next = !(currentlyRunning || UserDefaults.standard.bool(forKey: "moze.phoneAccess.enabled"))
    UserDefaults.standard.set(next, forKey: "moze.phoneAccess.enabled")
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self else { return }
      if next {
        try? self.startPhoneCompanion()
      } else {
        self.stopPhoneCompanion()
      }
    }
    return next
  }

  func triggerDiagnosticsExportFromMenu() {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      _ = try? self?.exportMacDiagnostics()
    }
  }

  func shutdown() {
    stopLocalLlm()
    streamTask?.cancel(); streamTask = nil; eventSink = nil
    stopPhoneCompanion()
    desktopServer?.stop(); desktopServer = nil; desktopToken = nil
    serverLock.lock(); let child = server; server = nil; serverLock.unlock()
    if child?.isRunning == true { child?.terminate() }
  }

  // A single native backdrop inside FlutterViewController's wrapper. Never add
  // siblings to the system-owned NSThemeFrame or reparent the Flutter view.
  private final class SidebarBackdrop: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
  }

  private weak var appearanceBackdrop: SidebarBackdrop?
  private var savedWindowAppearance: (opaque: Bool, color: NSColor?, view: NSColor?)?
  private var backdropUpdateScheduled = false
  private var wantsSidebarBlur = false

  private func updateAppearanceBackdrop(_ controller: FlutterViewController?, enabled: Bool) {
    guard let controller else { return }
    wantsSidebarBlur = enabled
    guard !backdropUpdateScheduled else { return }
    // A native preference acknowledgement must never wait on AppKit's layer
    // transaction. Coalesce theme writes, accessibility and resume reads.
    backdropUpdateScheduled = true
    DispatchQueue.main.async { [weak self, weak controller] in
      guard let self else { return }
      self.backdropUpdateScheduled = false
      guard let controller, controller.isViewLoaded, let window = controller.view.window,
            window.contentViewController === controller,
            window.contentView === controller.view else { return }
      let content = controller.view
      let visible = self.wantsSidebarBlur &&
        !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      if !visible {
        self.appearanceBackdrop?.removeFromSuperview()
        // AppKit can retain a detached view until the autorelease pool drains.
        // A weak reference alone is not a reliable indication of membership.
        self.appearanceBackdrop = nil
        if let saved = self.savedWindowAppearance {
          controller.backgroundColor = saved.view
          window.backgroundColor = saved.color
          window.isOpaque = saved.opaque
          self.savedWindowAppearance = nil
        }
        return
      }
      guard self.appearanceBackdrop?.superview !== content else { return }
      if self.savedWindowAppearance == nil {
        self.savedWindowAppearance = (window.isOpaque, window.backgroundColor, controller.backgroundColor)
      }
      let backdrop = SidebarBackdrop(frame: content.bounds)
      backdrop.autoresizingMask = [.width, .height]
      backdrop.blendingMode = .behindWindow
      backdrop.material = .sidebar
      backdrop.state = .followsWindowActiveState
      backdrop.setAccessibilityElement(false)
      content.addSubview(backdrop, positioned: .below, relativeTo: nil)
      window.isOpaque = false
      window.backgroundColor = .clear
      controller.backgroundColor = .clear
      self.appearanceBackdrop = backdrop
    }
  }

  private static func appearanceRecord(_ raw: String?) -> [String: Any]? {
    guard let raw, raw.utf8.count <= 4096,
          let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
          let seed = object["seed"] as? Int, (0xff000000...0xffffffff).contains(seed),
          let colors = object["colors"] as? [Int], colors.count <= 128,
          let font = object["font"] as? String, font.utf16.count <= 128 else { return nil }
    return object
  }

  func install(on controller: FlutterViewController, detached: Bool = false,
               scope: MozeDetachedScope? = nil) {
    if !detached {
      let prefs = UserDefaults.standard
      if prefs.object(forKey: "moze.welcome.pending") == nil,
         ProcessInfo.processInfo.environment["MOZE_QA_ISOLATED"] != "1",
         let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
        let existing = FileManager.default.fileExists(atPath: support.appendingPathComponent("MozeMac").path)
        prefs.set(!existing, forKey: "moze.welcome.pending")
      }
      controller.registrar(forPlugin: "MozeAppFramePlugin")
        .register(MozeAppFrameFactory(), withId: "moze/app-frame")
    }
    FlutterMethodChannel(name: "com.openmausbot.android/frontend", binaryMessenger: controller.engine.binaryMessenger)
      .setMethodCallHandler { [weak self, weak controller] call, result in
        guard let self else { result(FlutterError(code: "bridge_closed", message: nil, details: nil)); return }
        let args = call.arguments as? [String: Any] ?? [:]
        if detached && scope?.allows(call.method, args: args) != true {
          result(FlutterError(code: "detached_scope", message: "Unavailable in this window", details: nil))
          return
        }
        // Local display preferences must also work before the server is ready.
        // Keep these after the detached-window allowlist and on AppKit's thread.
        if call.method == "getLanguage" {
          result(UserDefaults.standard.string(forKey: "moze.language") ?? "system")
          return
        }
        if call.method == "getLaunchTarget" && !detached {
          result(["showWelcome": UserDefaults.standard.bool(forKey: "moze.welcome.pending")])
          return
        }
        if call.method == "completeWelcome" && !detached {
          UserDefaults.standard.set(false, forKey: "moze.welcome.pending")
          result(true)
          return
        }
        if call.method == "getAppearance" {
          let mode = UserDefaults.standard.string(forKey: "moze.appearance") ?? "dark"
          var response: [String: Any] = ["mode": mode, "dark": mode != "light", "amoled": mode == "amoled"]
          let custom = UserDefaults.standard.string(forKey: "moze.appearance.custom")
          let record = Self.appearanceRecord(custom)
          if record != nil { response["custom"] = custom }
          if let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
            let r = Int((accent.redComponent * 255).rounded())
            let g = Int((accent.greenComponent * 255).rounded())
            let b = Int((accent.blueComponent * 255).rounded())
            response["accent"] = 0xff000000 | (r << 16) | (g << 8) | b
          }
          if !detached {
            self.updateAppearanceBackdrop(controller, enabled: record?["sidebarBlur"] as? Bool == true)
          }
          result(response)
          return
        }
        if call.method == "getAppearanceFonts" && !detached {
          result(NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") && $0.utf16.count <= 128 }
              .sorted { $0.localizedStandardCompare($1) == .orderedAscending })
          return
        }
        if call.method == "setAppearance" && !detached {
          if let mode = args["mode"] as? String, args["custom"] == nil,
             ["system", "light", "dark", "amoled"].contains(mode) {
            UserDefaults.standard.set(mode, forKey: "moze.appearance")
            result(true)
          } else if let custom = args["custom"] as? String, args["mode"] == nil,
                    let record = Self.appearanceRecord(custom) {
            UserDefaults.standard.set(custom, forKey: "moze.appearance.custom")
            self.updateAppearanceBackdrop(controller, enabled: record["sidebarBlur"] as? Bool == true)
            result(true)
          } else { result(false) }
          return
        }
        if ["readPhoneRelay"].contains(call.method) {
          self.readPhoneReceipt(args, scope: detached ? scope : nil, result: result)
          return
        }
        if ["pickPhoneRelayFile", "savePhoneRelayFile", "pastePhoneRelayClipboard"].contains(call.method) {
          self.phoneRelayMedia(call, result)
          return
        }
        if ["pickChatAttachments", "pickRoutineAttachments", "pickBotAvatar", "importWorkspaceFiles"].contains(call.method) {
          self.pickFiles(call.method, result: result)
          return
        }
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            let value = try self.handle(call.method, args: args)
            let answer = detached ? scope?.record(call.method, value: value) ?? NSNull() : value
            DispatchQueue.main.async { result(answer) }
          } catch BridgeError.notImplemented {
            DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
          } catch {
            NSLog("[MozeMac] frontend request %@ failed: %@", call.method, error.localizedDescription)
            DispatchQueue.main.async { result(FlutterError(code: "moze_request", message: error.localizedDescription, details: nil)) }
          }
        }
      }
    if detached { return }
    FlutterMethodChannel(name: "com.openmausbot.android/moze-board", binaryMessenger: controller.engine.binaryMessenger)
      .setMethodCallHandler { [weak self] call, result in
        guard let self else { result(FlutterError(code: "bridge_closed", message: nil, details: nil)); return }
        DispatchQueue.global(qos: .userInitiated).async {
          do { let value = try self.handleBoard(call.method, args: call.arguments as? [String: Any] ?? [:])
            DispatchQueue.main.async { result(value) }
          } catch BridgeError.notImplemented {
            DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
          } catch { DispatchQueue.main.async { result(FlutterError(code: "moze_board", message: error.localizedDescription, details: nil)) } }
        }
      }
    if !detached {
      FlutterEventChannel(name: "com.openmausbot.android/frontend/chat-events", binaryMessenger: controller.engine.binaryMessenger)
        .setStreamHandler(self)
    }
    FlutterMethodChannel(name: "com.openmausbot.android/workspace-settings", binaryMessenger: controller.engine.binaryMessenger)
      .setMethodCallHandler { [weak self] call, result in
        guard let self else { result(FlutterError(code: "bridge_closed", message: nil, details: nil)); return }
        if call.method == "pickBackup" { self.pickBackup(result); return }
        DispatchQueue.global(qos: .userInitiated).async {
          do { let value = try self.workspaceSetting(call.method, args: call.arguments as? [String: Any] ?? [:]); DispatchQueue.main.async { result(value) } }
          catch BridgeError.notImplemented { DispatchQueue.main.async { result(FlutterMethodNotImplemented) } }
          catch { DispatchQueue.main.async { result(FlutterError(code: "workspace_settings_failed", message: error.localizedDescription, details: nil)) } }
        }
      }
    cleanupOrphanServers()
    startDesktopServer()
    startServer()
    DispatchQueue.global(qos: .utility).async { [weak self] in self?.writeDesktopInfo() }
    // A Mac that already allowed phone control (or already has paired devices)
    // keeps that choice across app launches; retry startup if the server takes a moment.
    let phoneAccess = UserDefaults.standard.bool(forKey: "moze.phoneAccess.enabled")
      || ProcessInfo.processInfo.environment["MOZE_PHONE_ACCESS"] == "1"
      || hasPairedDevices()
    if phoneAccess {
      UserDefaults.standard.set(true, forKey: "moze.phoneAccess.enabled")
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) { [weak self] in
        self?.startPhoneCompanionWithRetry(attempts: 3)
      }
    }
  }

  private func hasPairedDevices() -> Bool {
    guard let root = try? supportDirectory() else { return false }
    let file = root.appendingPathComponent("phone-companion/devices.json")
    guard let data = try? Data(contentsOf: file),
          let raw = try? JSONSerialization.jsonObject(with: data) else { return false }
    if let list = raw as? [[String: Any]] { return !list.isEmpty }
    if let obj = raw as? [String: Any], let list = obj["devices"] as? [[String: Any]] {
      return !list.isEmpty
    }
    return false
  }

  private func startPhoneCompanionWithRetry(attempts: Int) {
    for attempt in 1...max(1, attempts) {
      do {
        try startPhoneCompanion()
        return
      } catch {
        NSLog("[MozeMac] companion auto-start attempt %d failed: %@", attempt, error.localizedDescription)
        if attempt < attempts {
          Thread.sleep(forTimeInterval: TimeInterval(attempt * 2))
        }
      }
    }
  }

  /// The embedded remote desktop lives in this app process: ScreenCaptureKit
  /// frames and CGEvent input, reached only through a loopback HTTP server that
  /// the Companion proxies for an authenticated paired device. Nothing listens
  /// on a public interface and no separate app is involved.
  private func startDesktopServer() {
    desktopLock.lock(); defer { desktopLock.unlock() }
    if desktopServer != nil { return }
    var random = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
      NSLog("[MozeMac] desktop server token failed")
      return
    }
    let generated = Data(random).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    // The environment override exists for this build's own acceptance harness;
    // normal launches get a fresh random token every time.
    let token = ProcessInfo.processInfo.environment["MOZE_DESKTOP_TOKEN"] ?? generated
    desktopPort = chooseLoopbackPort(startingAt: 19_030)
    let server = MozeDesktopServer(port: desktopPort, token: token)
    guard server.start() else {
      NSLog("[MozeMac] desktop server failed to start on %d", Int(desktopPort))
      return
    }
    desktopServer = server
    desktopToken = token
    NSLog("[MozeMac] embedded desktop server on 127.0.0.1:%d", Int(desktopPort))
  }

  private func desktopEnvironment() -> [String: String] {
    desktopLock.lock(); defer { desktopLock.unlock() }
    guard desktopServer != nil, let token = desktopToken else { return [:] }
    return ["OMB_DESKTOP_PORT": String(desktopPort), "OMB_DESKTOP_TOKEN": token]
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    connectEvents()
    return nil
  }
  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    streamTask?.cancel(); streamTask = nil; eventSink = nil
    return nil
  }

  private func supportDirectory() throws -> URL {
    let root: URL
    if ProcessInfo.processInfo.environment["MOZE_QA_ISOLATED"] == "1" {
      guard let path = ProcessInfo.processInfo.environment["MOZE_APP_SUPPORT_DIRECTORY"],
            path.hasPrefix("/tmp/moze-") else {
        throw Self.error("隔离验收目录无效；为保护本机工作区，已停止启动本机服务")
      }
      root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    } else {
      root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        .appendingPathComponent("MozeMac", isDirectory: true)
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    return root
  }

  /// A crashed previous instance can leave the harness server and the Companion
  /// sidecar alive, holding 18889 and 19010. This launch then moves to another
  /// port, which looks like "the phone has to pair again". Only when no other
  /// Moze instance is running, terminate this bundle's own orphaned children.
  private func cleanupOrphanServers() {
    let identifier = Bundle.main.bundleIdentifier ?? "app.moze.macos"
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
      .filter { $0.processIdentifier != getpid() }
    guard others.isEmpty else { return }
    let base = Bundle.main.bundleURL.path
    terminateMatching("\(base)/Contents/MacOS/moze-node \(base)/Contents/Resources/server/index.js")
    terminateMatching("\(base)/Contents/MacOS/moze-node --experimental-strip-types")
    for _ in 0..<20 {
      if isPortAvailable(18_889) && isPortAvailable(19_010) { break }
      Thread.sleep(forTimeInterval: 0.1)
    }
    NSLog("[MozeMac] orphan server/companion cleanup done")
  }

  private func terminateMatching(_ pattern: String) {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    child.arguments = ["-f", pattern]
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    do {
      try child.run()
      child.waitUntilExit()
    } catch {
      NSLog("[MozeMac] pkill failed: %@", error.localizedDescription)
    }
  }

  private func startServer() {
    serverLock.lock(); defer { serverLock.unlock() }
    guard server?.isRunning != true, !serverStarting else { return }
    do {
      localPort = chooseLoopbackPort(startingAt: localPort)
      let root = try supportDirectory()
      let data = root.appendingPathComponent("workspace-phone", isDirectory: true)
      try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: data.path)
      let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/moze-node").path
      let entry = Bundle.main.resourceURL?.appendingPathComponent("server/index.js").path ?? ""
      guard FileManager.default.isExecutableFile(atPath: executable), FileManager.default.fileExists(atPath: entry) else { return }
      let child = Process()
      child.executableURL = URL(fileURLWithPath: executable)
      child.arguments = [entry]
      child.environment = ProcessInfo.processInfo.environment.merging([
        "OMB_DATA_DIR": data.path,
        "OMB_PORT": String(localPort), "OMB_WEBHOOK_PORT": String(localPort + 1), "OMB_HOST": "127.0.0.1",
        "OMB_DISABLE_TELEMETRY": "1", "OMB_MOZE_BOARD": "1", "OMB_APP_VERSION": runtimeVersion,
        "MOZE_RUNTIME_PROFILE": isCommunityByo ? "community-byo" : "daily"
      ]) { _, new in new }
      let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
      if FileManager.default.isExecutableFile(atPath: helpers.appendingPathComponent("opencode").path) {
        var environment = child.environment ?? [:]
        environment["PATH"] = helpers.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        environment["OPENCODE_DISABLE_AUTOUPDATE"] = "1"
        child.environment = environment
      }
      child.standardOutput = FileHandle.nullDevice
      child.standardError = FileHandle.nullDevice
      child.terminationHandler = { process in
        NSLog("[MozeMac] embedded service exited reason=%d status=%d", process.terminationReason.rawValue, process.terminationStatus)
        self.serverLock.lock(); self.server = nil; self.serverStarting = false; self.serverLock.unlock()
      }
      serverStarting = true
      try child.run(); server = child; serverStarting = false
    } catch {
      NSLog("[MozeMac] embedded service launch failed: %@", error.localizedDescription)
      serverStarting = false
    }
  }

  private func ready() throws {
    startServer()
    for _ in 0..<60 {
      if let health = try? request("GET", "/api/health", auth: false),
         (health["pid"] as? NSNumber)?.intValue == Int(server?.processIdentifier ?? -1) { return }
      Thread.sleep(forTimeInterval: 0.25)
    }
    NSLog("[MozeMac] local service readiness timed out childPid=%d running=%d", Int(server?.processIdentifier ?? -1), server?.isRunning == true ? 1 : 0)
    throw NSError(domain: "Moze", code: 1, userInfo: [NSLocalizedDescriptionKey: "本机工作区服务暂不可用"])
  }

  private func chooseLoopbackPort(startingAt preferred: UInt16) -> UInt16 {
    for offset in 0..<100 {
      let first = preferred + UInt16(offset * 2)
      if isPortAvailable(first) && isPortAvailable(first + 1) { return first }
    }
    return preferred
  }

  private func startPhoneCompanion() throws {
    companionLock.lock()
    if companionProcess?.isRunning == true { companionLock.unlock(); return }
    guard !companionStarting else { companionLock.unlock(); throw Self.error("手机连接服务正在启动，请稍后刷新") }
    companionStarting = true
    companionLock.unlock()
    defer { companionLock.lock(); companionStarting = false; companionLock.unlock() }

    try ready()
    terminateStaleCompanions()
    companionPort = chooseLoopbackPort(startingAt: 19_010)
    controlPort = companionPort + 1
    let root = try supportDirectory()
    let data = root.appendingPathComponent("phone-companion", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: data.path)
    guard let entry = Bundle.main.resourceURL?.appendingPathComponent("companion/src/index.ts").path,
          FileManager.default.fileExists(atPath: entry) else {
      throw Self.error("此 Mac Moze 构建缺少官方 Companion 服务组件")
    }
    var random = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
      throw Self.error("无法建立本机安全控制通道")
    }
    let controlToken = Data(random).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    startDesktopServer()
    let child = Process()
    child.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/moze-node")
    child.arguments = ["--experimental-strip-types", entry]
    var companionEnv = [
      "OMB_DATA_DIR": root.path,
      "OMB_COMPANION_DIR": data.path,
      "OMB_PORT": String(localPort),
      "OMB_WEBHOOK_PORT": String(localPort + 1),
      "OMB_COMPANION_PORT": String(companionPort),
      "OMB_CONTROL_PORT": String(controlPort),
      "OMB_CONTROL_TOKEN": controlToken,
      "OMB_COMPANION_ROUTES": "wifi",
      "OMB_COMPANION_TLS": "1",
      "MOZE_NATIVE_PHONE_SNAPSHOTS": "1",
      "OMB_COMPANION_NAME": "Moze Mac",
      "OMB_HOST": "127.0.0.1",
      "OMB_DISABLE_TELEMETRY": "1",
      "OMB_APP_VERSION": runtimeVersion,
      "OMB_DESKTOP_INFO_FILE": root.appendingPathComponent("desktop.json").path,
    ]
    for (key, value) in desktopEnvironment() { companionEnv[key] = value }
    child.environment = ProcessInfo.processInfo.environment.merging(companionEnv) { _, new in new }
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    child.terminationHandler = { [weak self] process in
      guard let self else { return }
      self.companionLock.lock()
      if self.companionProcess?.processIdentifier == process.processIdentifier {
        self.companionProcess = nil
        self.companionControlToken = nil
        self.pairingTokenByOfferID.removeAll()
      }
      self.companionLock.unlock()
    }
    writeDesktopInfo()
    do {
      try child.run()
      companionLock.lock()
      companionProcess = child
      companionControlToken = controlToken
      companionLock.unlock()
    } catch {
      throw Self.error("本机 Companion 服务未能启动：\(error.localizedDescription)")
    }
    var lastError: Error?
    for _ in 0..<40 {
      if child.isRunning, let state = try? companionControlRequest("GET", "/state") {
        let lan = state["lan"] as? String
        let port = (state["port"] as? NSNumber)?.intValue ?? Int(companionPort)
        companionLock.lock()
        cachedCompanionAddress = lan.map { "\($0):\(port)" }
        companionLock.unlock()
        return
      }
      lastError = NSError(domain: "MozeCompanion", code: 1, userInfo: [NSLocalizedDescriptionKey: "本机 Companion 服务未就绪"])
      Thread.sleep(forTimeInterval: 0.25)
    }
    stopPhoneCompanion()
    throw lastError ?? Self.error("本机 Companion 服务未就绪")
  }

  /// A previous app instance (or a crash) can leave the sidecar holding 19010,
  /// which would push this launch onto another port and make the paired phone's
  /// saved address look offline. Kill only this bundle's companion child, then
  /// give the kernel a moment to release the port before choosing one.
  private func terminateStaleCompanions() {
    let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/moze-node").path
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    child.arguments = ["-f", "\(executable) --experimental-strip-types"]
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    do {
      try child.run()
      child.waitUntilExit()
      NSLog("[MozeMac] stale companion cleanup status=%d", child.terminationStatus)
    } catch {
      NSLog("[MozeMac] stale companion cleanup failed: %@", error.localizedDescription)
    }
    for _ in 0..<20 where !isPortAvailable(19_010) {
      Thread.sleep(forTimeInterval: 0.1)
    }
  }

  private func stopPhoneCompanion() {
    companionLock.lock()
    let child = companionProcess
    companionProcess = nil
    companionControlToken = nil
    cachedCompanionAddress = nil
    pairingTokenByOfferID.removeAll()
    companionLock.unlock()
    if let child, child.isRunning {
      child.terminate()
      child.waitUntilExit()
    }
  }

  private func rustdeskAppURL() -> URL? {
    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.carriez.rustdesk") { return app }
    let fallback = URL(fileURLWithPath: "/Applications/RustDesk.app")
    return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
  }

  private func rustdeskExecutableURL() -> URL? {
    guard let app = rustdeskAppURL() else { return nil }
    if let executable = Bundle(url: app)?.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) { return executable }
    let fallback = app.appendingPathComponent("Contents/MacOS/RustDesk")
    return FileManager.default.isExecutableFile(atPath: fallback.path) ? fallback : nil
  }

  /// One read serves a minute: the ID only changes on reinstall, and a failure is cached too so a broken install is cheap.
  private func rustdeskID() -> String? {
    desktopLock.lock(); defer { desktopLock.unlock() }
    if let cached = rustdeskIDCache, Date().timeIntervalSince(cached.readAt) < 60 { return cached.id }
    let id = readRustdeskID()
    rustdeskIDCache = (id, Date())
    return id
  }

  private func readRustdeskID() -> String? {
    guard let executable = rustdeskExecutableURL() else { return nil }
    let child = Process()
    child.executableURL = executable
    child.arguments = ["--get-id"]
    let pipe = Pipe()
    child.standardOutput = pipe
    child.standardError = FileHandle.nullDevice
    do { try child.run() } catch { return nil }
    let deadline = Date().addingTimeInterval(3)
    while child.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    if child.isRunning {
      child.terminate()
      child.waitUntilExit()
      return nil
    }
    child.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          text.range(of: "^\\d{5,12}$", options: .regularExpression) != nil else { return nil }
    return text
  }

  private func hostDesktopState() -> [String: Any] {
    desktopLock.lock(); let server = desktopServer; desktopLock.unlock()
    if let server {
      var state = server.info()
      state["available"] = true
      state["running"] = true
      return state
    }
    return [
      "available": false,
      "running": false,
      "screenRecording": CGPreflightScreenCaptureAccess(),
      "accessibility": AXIsProcessTrusted(),
      "width": Int(CGDisplayBounds(CGMainDisplayID()).width.rounded()),
      "height": Int(CGDisplayBounds(CGMainDisplayID()).height.rounded()),
      "hint": "内嵌桌面服务尚未启动，请重新打开 Moze。",
    ]
  }

  /// Never throws: a missing RustDesk still yields a "not installed" snapshot, and a bad support directory only logs.
  private func writeDesktopInfo() {
    do {
      let state = hostDesktopState()
      var rustdesk: [String: Any] = [
        "installed": state["installed"] ?? false,
        "running": state["running"] ?? false,
        "ready": state["ready"] ?? false,
        "id": state["id"] ?? NSNull(),
      ]
      if let version = state["version"] as? String { rustdesk["version"] = version }
      let file = try supportDirectory().appendingPathComponent("desktop.json")
      let data = try JSONSerialization.data(withJSONObject: ["rustdesk": rustdesk], options: [.sortedKeys])
      try data.write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    } catch {
      NSLog("[MozeMac] desktop info write failed: %@", error.localizedDescription)
    }
  }

  /// Hands off to the installed RustDesk app; the ID is informational and no password is ever passed.
  private func openComputerDesktop(_ args: [String: Any]) -> [String: Any] {
    guard let app = rustdeskAppURL() else { return ["state": "notInstalled"] }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    let semaphore = DispatchSemaphore(value: 0)
    var failure: Error?
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
      failure = error
      semaphore.signal()
    }
    if semaphore.wait(timeout: .now() + 5) == .timedOut { return ["state": "failed", "error": "无法打开 RustDesk：启动超时"] }
    if let failure { return ["state": "failed", "error": "无法打开 RustDesk：\(failure.localizedDescription)"] }
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.carriez.rustdesk").first?.activate(options: [])
    return ["state": "handedOff"]
  }

  /// Single timeout-bounded HTTP helper shared across all bridge calls so concurrent
  /// requests never accumulate orphaned blocking URLSession callbacks.
  private func syncDataTask(_ req: URLRequest, timeoutSeconds: TimeInterval? = nil) throws -> (Data, HTTPURLResponse) {
    let deadline = timeoutSeconds ?? max(10, req.timeoutInterval + 5)
    let semaphore = DispatchSemaphore(value: 0)
    var responseData = Data()
    var response: URLResponse?
    var failure: Error?
    let task = requestSession.dataTask(with: req) { data, res, error in
      responseData = data ?? Data()
      response = res
      failure = error
      semaphore.signal()
    }
    task.resume()
    if semaphore.wait(timeout: .now() + deadline) == .timedOut {
      task.cancel()
      throw Self.error("请求本地服务超时")
    }
    if let failure { throw failure }
    guard let http = response as? HTTPURLResponse else {
      throw Self.error("本地服务返回了无效响应")
    }
    return (responseData, http)
  }

  private func companionControlRequest(_ method: String, _ path: String, body: Any? = nil) throws -> [String: Any] {
    companionLock.lock(); let token = companionControlToken; let port = controlPort; companionLock.unlock()
    guard let token else { throw Self.error("Mac 手机连接尚未开启") }
    let components = URLComponents(string: "http://127.0.0.1:\(port)\(path.hasPrefix("/") ? path : "/\(path)")")!
    guard let url = components.url else { throw Self.error("本机 Companion 控制地址无效") }
    var req = URLRequest(url: url, timeoutInterval: 8)
    req.httpMethod = method
    req.setValue(token, forHTTPHeaderField: "x-openmausbot-control-token")
    if let body {
      req.httpBody = try JSONSerialization.data(withJSONObject: body)
      req.setValue("application/json", forHTTPHeaderField: "content-type")
    }
    let (responseData, http) = try syncDataTask(req, timeoutSeconds: 10)
    let status = http.statusCode
    let payload = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any] ?? [:]
    guard (200..<300).contains(status) else { throw Self.error(payload["error"] as? String ?? "Companion 请求失败 (HTTP \(status))") }
    return payload
  }

  private static func validPhoneWorkspaceID(_ id: String) -> Bool {
    return id.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil
  }

  // Renaming a phone changes only its local caption. The model remains
  // visible, and a replacement pairing always receives a new device ID.
  private static func pairedPhoneCaption(_ raw: String) -> String {
    let clean = raw.unicodeScalars.filter {
      !CharacterSet.controlCharacters.contains($0) &&
        !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value)
    }
    return String(String(clean).trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
  }

  private func changePairedPhone(_ args: [String: Any], revoke: Bool) throws -> [String: Any] {
    guard let id = args["id"] as? String, Self.validPhoneWorkspaceID(id),
          !id.contains(where: { $0.isNewline }) else { throw Self.error("手机标识无效") }
    let state = try companionControlRequest("GET", "/state")
    guard state["devicesUnreadable"] as? Bool != true,
          let rows = state["devices"] as? [[String: Any]],
          rows.filter({ ($0["id"] as? String) == id }).count == 1 else {
      throw Self.error("找不到这台手机，请刷新已配对列表")
    }
    let key = "moze.paired-phone.alias." + id
    if revoke {
      // The authenticated control endpoint also disconnects streams and
      // invalidates the phone relay. Never substitute a local list removal.
      let updated = try companionControlRequest("DELETE", "/devices/" + id)
      guard updated["devicesUnreadable"] as? Bool != true,
            let remaining = updated["devices"] as? [[String: Any]],
            !remaining.contains(where: { $0["id"] as? String == id }) else {
        throw Self.error("未能确认撤销，请刷新已配对列表")
      }
      UserDefaults.standard.removeObject(forKey: key)
    } else {
      let caption = Self.pairedPhoneCaption(args["name"] as? String ?? "")
      guard !caption.isEmpty, caption.utf16.count <= 60 else {
        throw Self.error("请输入 1 到 60 个字符的手机名称")
      }
      UserDefaults.standard.set(caption, forKey: key)
      guard UserDefaults.standard.string(forKey: key) == caption else {
        throw Self.error("手机名称保存失败")
      }
    }
    return ["ok": true, "id": id]
  }

  private func phoneAccessState(pairingOnly: Bool = false) throws -> [String: Any] {
    if !pairingOnly { writeDesktopInfo() }
    companionLock.lock(); let running = companionProcess?.isRunning == true; companionLock.unlock()
    guard running else {
      return ["supported": true, "enabled": false, "ready": false, "transport": "local-wifi",
              "desktop": pairingOnly ? [:] : hostDesktopState()]
    }
    let state = try companionControlRequest("GET", "/state")
    let lan = state["lan"] as? String
    let port = (state["port"] as? NSNumber)?.intValue ?? Int(companionPort)
    // A locked phone keeps its delegated channel, not necessarily its UI SSE.
    // Never infer liveness from lastSeenAt or a cached conversation index.
    var connected = Set(state["connectedDeviceIds"] as? [String] ?? [])
    if state["tls"] as? Bool == true {
      connected.formUnion(state["delegatedPhoneIds"] as? [String] ?? [])
    }
    let devicesUnreadable = state["devicesUnreadable"] as? Bool == true ||
      !(state["devices"] is [[String: Any]])
    let phoneRows: [[String: Any]] = (devicesUnreadable ? [] :
      state["devices"] as? [[String: Any]] ?? []).compactMap { row in
      guard let id = row["id"] as? String, Self.validPhoneWorkspaceID(id) else { return nil }
      let model = Self.pairedPhoneCaption(row["name"] as? String ?? "Phone")
      let alias = UserDefaults.standard.string(forKey: "moze.paired-phone.alias." + id)
      return ["id": id, "name": alias ?? model, "modelName": model,
              "lastSeenAt": row["lastSeenAt"] as? NSNumber ?? 0,
              "createdAt": row["createdAt"] as? NSNumber ?? 0,
              "pending": row["pending"] as? Bool == true, "connected": connected.contains(id)]
    }
    let tls = (state["tls"] as? Bool) == true
    let tlsFingerprint = state["tlsFingerprint"] as? String
    let address = lan.map { "\($0):\(port)" }
    companionLock.lock()
    cachedCompanionAddress = address
    companionLock.unlock()
    return [
      "supported": true,
      "enabled": true,
      "ready": address != nil,
      "address": address as Any? ?? NSNull(),
      "transport": tls ? "local-wifi-tls" : "local-wifi-unencrypted",
      "endToEndEncrypted": tls,
      "tls": tls,
      "tlsFingerprint": tlsFingerprint as Any? ?? NSNull(),
      "pairedPhones": phoneRows,
      "pairingProgress": Self.phonePairingProgress(state),
      "devicesUnreadable": devicesUnreadable,
      "desktop": pairingOnly ? [:] : hostDesktopState(),
    ]
  }

  // Only non-secret status fields cross the method channel. Never pass the
  // Companion state object, the pairing token, or the control bearer through.
  private static func phonePairingProgress(_ state: [String: Any]) -> [String: Any] {
    guard let progress = state["pairingProgress"] as? [String: Any] else { return [:] }
    var result: [String: Any] = ["openRef": NSNull()]
    if let ref = progress["openRef"] as? String, UUID(uuidString: ref) != nil {
      result["openRef"] = ref
    }
    if let receipt = progress["receipt"] as? [String: Any],
       let ref = receipt["ref"] as? String, UUID(uuidString: ref) != nil,
       let id = receipt["id"] as? String, validPhoneWorkspaceID(id),
       let confirmed = receipt["confirmed"] as? Bool {
      result["receipt"] = ["id": id, "ref": ref, "confirmed": confirmed]
    }
    return result
  }

  private func companionPairingOffers() throws -> [String: Any] {
    writeDesktopInfo()
    companionLock.lock(); let running = companionProcess?.isRunning == true; companionLock.unlock()
    guard running else { return ["host": "", "offers": []] }
    let state = try companionControlRequest("GET", "/state")
    guard let pairing = state["pairing"] as? [String: Any],
          let token = pairing["token"] as? String,
          let code = pairing["code"] as? String,
          let lan = state["lan"] as? String,
          let port = state["port"] as? NSNumber else {
      return ["host": "", "offers": []]
    }
    let tlsFingerprint = state["tlsFingerprint"] as? String
    let hosts = state["hosts"] as? [String] ?? []
    let bonjourHost = hosts.first { $0.lowercased().hasSuffix(".local") }
    let bonjourAddress = bonjourHost.map { "\($0):\(port.intValue)" }
    let id: String
    companionLock.lock()
    if let existing = pairingTokenByOfferID.first(where: { $0.value == token })?.key { id = existing }
    else { id = UUID().uuidString; pairingTokenByOfferID = [id: token] }
    companionLock.unlock()
    let desktop = hostDesktopState()
    let link = try pairingLink(
      address: "\(lan):\(port.intValue)",
      token: token,
      code: code,
      desktop: desktop["id"] as? String,
      tlsFingerprint: tlsFingerprint,
      bonjour: bonjourAddress
    )
    guard let image = qrImage(link) else { throw Self.error("无法生成配对二维码") }
    let expiresAt = (pairing["expiresAt"] as? NSNumber)?.int64Value ?? 0
    let offer: [String: Any] = [
      "id": id,
      "pairingRef": Self.phonePairingProgress(state)["openRef"] ?? NSNull(),
      "code": code,
      "expiresAt": expiresAt,
      "qr": image,
      "tls": tlsFingerprint != nil,
      "tlsFingerprint": tlsFingerprint as Any? ?? NSNull(),
      "hint": tlsFingerprint != nil
          ? "同一 Wi-Fi 下通过 TLS 证书指纹加密直连"
          : "Same trusted Wi-Fi only · E2E is not available in this build",
      "desktop": desktop,
    ]
    if ProcessInfo.processInfo.environment["MOZE_QA_ISOLATED"] == "1" {
      let fixture = try supportDirectory().appendingPathComponent("pairing-qr.png")
      try image.write(to: fixture, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.path)
    }
    return ["host": "\(lan):\(port.intValue)", "offers": [offer]]
  }

  private func createCompanionPairingOffer() throws -> [String: Any] {
    companionLock.lock(); let running = companionProcess?.isRunning == true; companionLock.unlock()
    guard running else { throw Self.error("先开启“允许手机控制”，再生成配对二维码") }
    let previous = try companionControlRequest("GET", "/state")
    guard previous["devicesUnreadable"] as? Bool != true,
          previous["devices"] is [[String: Any]] else {
      throw Self.error("无法读取已配对手机，请检查后再生成二维码")
    }
    _ = try companionControlRequest("POST", "/pairing")
    guard let offer = (try companionPairingOffers())["offers"] as? [[String: Any]], let first = offer.first else {
      throw Self.error("Mac 当前没有可供手机连接的局域网地址")
    }
    return first
  }

  private func pairingLink(
    address: String,
    token: String,
    code: String,
    desktop: String?,
    tlsFingerprint: String?,
    bonjour: String?
  ) throws -> String {
    guard token.range(of: "^omb_pair_[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil,
          code.range(of: "^\\d{6}$", options: .regularExpression) != nil else {
      throw Self.error("Companion 返回了无效的一次性配对凭据")
    }
    var components = URLComponents()
    components.scheme = "openmausbot"
    components.host = "pair"
    var query = [
      URLQueryItem(name: "address", value: address),
      URLQueryItem(name: "token", value: token),
      URLQueryItem(name: "code", value: code),
      URLQueryItem(name: "name", value: "Moze Mac"),
    ]
    if let tlsFingerprint, tlsFingerprint.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil {
      query.append(URLQueryItem(name: "scheme", value: "https"))
      query.append(URLQueryItem(name: "fp", value: tlsFingerprint))
    }
    if let bonjour, !bonjour.isEmpty {
      query.append(URLQueryItem(name: "bonjour", value: bonjour))
    }
    if let desktop { query.append(URLQueryItem(name: "desktop", value: desktop)) }
    components.queryItems = query
    guard let link = components.string, link.utf8.count < 2_200 else { throw Self.error("配对二维码内容无效") }
    return link
  }

  private func qrImage(_ text: String) -> Data? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
          let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
    return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
  }

  private func isPortAvailable(_ port: UInt16) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return false }; defer { close(fd) }
    var reuse: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(port).bigEndian; address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    return withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 } }
  }

  private func token() throws -> String {
    tokenLock.lock(); defer { tokenLock.unlock() }
    if let saved = localSessionToken { return saved }
    let label = "Moze local desktop"
    let pairing = try request("POST", "/api/auth/pairing", body: ["label": label, "scopes": ["admin", "client"]], auth: false)
    guard let code = pairing["code"] as? String else { throw Self.error("本机工作区未能生成安全配对凭据") }
    let paired = try request("POST", "/api/auth/pair", body: ["code": code, "label": label], auth: false)
    guard let value = paired["token"] as? String else { throw Self.error("本机工作区配对未完成") }
    localSessionToken = value
    localSessionID = (paired["session"] as? [String: Any])?["id"] as? String
    return value
  }

  private func request(_ method: String, _ path: String, body: Any? = nil, auth: Bool = true) throws -> [String: Any] {
    let usedToken = auth ? try token() : nil
    let first = try performRequest(method, path, body: body, token: usedToken)
    if first.status == 401, let usedToken, auth {
      let (renewedToken, staleSessionID) = try renewLocalSession(rejected: usedToken)
      let retry = try performRequest(method, path, body: body, token: renewedToken)
      guard (200..<300).contains(retry.status) else {
        throw Self.error(retry.payload["error"] as? String ?? "请求失败 (HTTP \(retry.status))")
      }
      if let staleSessionID {
        DispatchQueue.global(qos: .utility).async { [weak self] in
          _ = try? self?.request("DELETE", "/api/auth/sessions/\(staleSessionID)")
        }
      }
      return retry.payload
    }
    guard (200..<300).contains(first.status) else {
      throw Self.error(first.payload["error"] as? String ?? "请求失败 (HTTP \(first.status))")
    }
    return first.payload
  }

  private func performRequest(_ method: String, _ path: String, body: Any?, token: String?) throws -> (status: Int, payload: [String: Any]) {
    var url = baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    if let q = path.firstIndex(of: "?") {
      let rawPath = String(path[..<q]); let query = String(path[path.index(after: q)...])
      url = baseURL.appendingPathComponent(rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false); components?.percentEncodedQuery = query; url = components?.url ?? url
    }
    var req = URLRequest(url: url, timeoutInterval: 45); req.httpMethod = method
    if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body); req.setValue("application/json", forHTTPHeaderField: "content-type") }
    if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization") }
    let (responseData, http) = try syncDataTask(req, timeoutSeconds: 50)
    return (http.statusCode,
            (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any] ?? [:])
  }

  private func renewLocalSession(rejected: String) throws -> (token: String, oldSessionID: String?) {
    tokenLock.lock()
    if let current = localSessionToken, current != rejected {
      let sessionID = localSessionID
      tokenLock.unlock()
      return (current, sessionID)
    }
    let staleID = localSessionID
    localSessionToken = nil
    localSessionID = nil
    tokenLock.unlock()
    return (try token(), staleID)
  }

  private func requestData(_ method: String, _ path: String) throws -> Data {
    let authToken = try token()
    let url = baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    var req = URLRequest(url: url, timeoutInterval: 120); req.httpMethod = method
    req.setValue("Bearer \(authToken)", forHTTPHeaderField: "authorization")
    let (responseData, http) = try syncDataTask(req, timeoutSeconds: 125)
    guard (200..<300).contains(http.statusCode) else { throw Self.error("下载备份失败 (HTTP \(http.statusCode))") }
    return responseData
  }

  private func requestRaw(_ method: String, _ path: String, bytes: Data, mime: String) throws -> [String: Any] {
    let authToken = try token()
    var req = URLRequest(url: URLComponents(string: baseURL.absoluteString + "/" + path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))!.url!, timeoutInterval: 180)
    req.httpMethod = method; req.httpBody = bytes; req.setValue(mime, forHTTPHeaderField: "content-type")
    req.setValue("Bearer \(authToken)", forHTTPHeaderField: "authorization")
    let (responseData, http) = try syncDataTask(req, timeoutSeconds: 185)
    let json = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any] ?? [:]
    guard (200..<300).contains(http.statusCode) else { throw Self.error(json["error"] as? String ?? "上传备份失败 (HTTP \(http.statusCode))") }
    return json
  }

  private func pickFiles(_ method: String, result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      let panel = NSOpenPanel()
      panel.canChooseFiles = true; panel.canChooseDirectories = false
      panel.allowsMultipleSelection = method != "pickBotAvatar"
      if method == "pickBotAvatar" { panel.allowedContentTypes = [.image] }
      guard panel.runModal() == .OK, !panel.urls.isEmpty else {
        result(method == "pickBotAvatar" ? nil : (method == "importWorkspaceFiles" ? ["count": 0] : [])); return
      }
      let urls = panel.urls
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let value: Any
          if method == "importWorkspaceFiles" {
            value = try self.importWorkspaceFiles(urls: urls)
          } else {
            let uploaded = method == "pickBotAvatar" ? [] : try urls.map { try self.upload(url: $0) }
            if method == "pickBotAvatar" {
              guard let url = urls.first, let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Self.error("无法读取所选图片") }
              let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
              value = ["bytes": bytes, "mime": mime, "name": url.lastPathComponent]
            } else { value = uploaded }
          }
          DispatchQueue.main.async { result(value) }
        } catch { DispatchQueue.main.async { result(FlutterError(code: "file_upload_failed", message: error.localizedDescription, details: nil)) } }
      }
    }
  }

  private func upload(url: URL) throws -> [String: Any] {
    let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
    let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    let image = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    return try uploadBytes(bytes, mime: mime, name: url.lastPathComponent, image: image)
  }

  private func uploadBytes(_ bytes: Data, mime: String, name: String, image: Bool) throws -> [String: Any] {
    guard bytes.count <= 110 * 1024 * 1024 else { throw Self.error("文件超过 110 MB") }
    try ready()
    let authToken = try token()
    var components = URLComponents(url: baseURL.appendingPathComponent(image ? "api/attachments" : "api/files"), resolvingAgainstBaseURL: false)!
    var items = [URLQueryItem(name: "uploadId", value: UUID().uuidString)]
    if !image { items.insert(URLQueryItem(name: "name", value: name), at: 0) }
    components.queryItems = items
    var req = URLRequest(url: components.url!, timeoutInterval: 120)
    req.httpMethod = "POST"
    req.httpBody = bytes
    req.setValue(mime, forHTTPHeaderField: "content-type")
    req.setValue("Bearer \(authToken)", forHTTPHeaderField: "authorization")
    let (data, http) = try syncDataTask(req, timeoutSeconds: 125)
    guard (200..<300).contains(http.statusCode), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Self.error("文件上传失败 (HTTP \(http.statusCode))") }
    return ["id": UUID().uuidString, "kind": image ? "image" : "file", "path": json["path"] ?? "", "name": json["name"] ?? name, "mime": json["mime"] ?? mime, "size": json["bytes"] ?? bytes.count]
  }

  private func workspaceSetting(_ method: String, args: [String: Any]) throws -> Any? {
    try ready()
    switch method {
    case "usage":
      let value = try request("GET", "/api/usage"); let total = value["total"] as? [String: Any] ?? [:]
      return ["cost": total["costUsd"] ?? NSNull(), "turns": total["steps"] ?? 0, "tokens": total["tokens"] ?? 0]
    case "account", "signIn", "checkSignIn", "signOut": return ["signedIn": false, "connecting": false, "needsAttention": false, "unavailable": true, "message": "此桌面工作区未连接 Moze Cloud。"]
    case "openSignIn", "openBilling", "openOrganisation", "openTransfer":
      let url = URL(string: (args["url"] as? String) ?? "https://cloud.openmausbot.com/cloud")!
      DispatchQueue.main.async { NSWorkspace.shared.open(url) }; return true
    case "backup":
      let s = try request("GET", "/api/workspace-backup/status"); return ["workspace": try supportDirectory().appendingPathComponent("workspace-phone").path, "busy": s["busy"] ?? false, "pending": s["pendingRestore"] ?? false, "safetyCopy": s["safetyCopyPath"] ?? NSNull()]
    case "progress": return NSNull()
    case "exportDocument501":
      return try MozeDocumentOutput.save(args,
        transcript: { id in try self.requestData("GET", "/api/threads/\(self.key(id))/export") },
        persist: { data, name in try self.saveUnique(data, name: name, base: self.supportDirectory(), folder: "exports") })
    case "exportBackup":
      let password = args["password"] as? String ?? ""
      guard password.count >= 12 else { throw Self.error("备份密码至少需要 12 个字符") }
      let job = try request("POST", "/api/workspace-backup/export", body: ["password": password, "clientState": [:]])
      guard let id = job["id"] as? String else { throw Self.error("备份没有返回下载编号") }
      let data = try requestData("GET", "/api/workspace-backup/download/\(id)")
      let name = (job["filename"] as? String) ?? "Moze-workspace.ombbackup"
      let file = try saveUnique(data, name: name, base: supportDirectory(), folder: "exports")
      exportedBackupURL = file
      return ["name": file.lastPathComponent, "bytes": data.count]
    case "shareBackup":
      guard let file = exportedBackupURL else { throw Self.error("请先导出备份") }
      DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([file]) }; return true
    case "previewBackup":
      let attempt = try backupVisit501.beginPreview()
      let file = attempt.file
      let password = args["password"] as? String ?? ""; guard password.count >= 12 else { throw Self.error("备份密码至少需要 12 个字符") }
      let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
      let upload = try requestRaw("POST", "/api/workspace-backup/upload", bytes: bytes, mime: "application/octet-stream")
      guard let id = upload["id"] as? String else { throw Self.error("备份上传未返回编号") }
      let preview = try request("POST", "/api/workspace-backup/preview", body: ["id": id, "password": password])
      return try backupVisit501.finishPreview(attempt, response: preview)
    case "restoreBackup":
      let id = try backupVisit501.consume(args)
      let result = try request("POST", "/api/workspace-backup/restore", body: ["id": id, "confirmation": "REPLACE"])
      return try MozeBackupVisit.receipt(result, expected: id)
    case "restart":
      shutdown(); startServer(); return true
    case "exportDiagnostics":
      return try exportMacDiagnostics()
    default: throw BridgeError.notImplemented
    }
  }

  private func pickBackup(_ result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      let selection = self.backupVisit501.beginSelection()
      let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
      guard panel.runModal() == .OK, let file = panel.url else { result(false); return }
      result(self.backupVisit501.select(file, generation: selection))
    }
  }

  private func phoneRelayMedia(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      let limit = 262_144
      let args = call.arguments as? [String: Any] ?? [:]
      if call.method == "pickPhoneRelayFile" {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { result(nil); return }
        do {
          let payload = try MozePhoneRelayClipboard.readFile(url)
          result(["name": payload.name, "data": payload.data.base64EncodedString()])
        } catch {
          result(FlutterError(code: "phone_relay_file", message: error.localizedDescription, details: nil))
        }
        return
      }
      if call.method == "pastePhoneRelayClipboard" {
        do {
          guard let payload = try MozePhoneRelayClipboard.fromPasteboard() else {
            result(nil)
            return
          }
          result(["name": payload.name, "data": payload.data.base64EncodedString()])
        } catch {
          result(FlutterError(code: "phone_relay_clipboard", message: error.localizedDescription, details: nil))
        }
        return
      }
      guard let name = args["name"] as? String, Self.validRelayFileName(name),
        let encoded = args["data"] as? String, encoded.utf8.count <= ((limit + 2) / 3) * 4,
        let data = Data(base64Encoded: encoded), data.count <= limit else { result(false); return }
      let panel = NSSavePanel()
      panel.nameFieldStringValue = name
      panel.canCreateDirectories = true
      guard panel.runModal() == .OK, let url = panel.url else { result(false); return }
      let accessed = url.startAccessingSecurityScopedResource()
      defer { if accessed { url.stopAccessingSecurityScopedResource() } }
      do { try data.write(to: url, options: [.withoutOverwriting]); result(true) }
      catch { result(FlutterError(code: "phone_relay_file", message: "Could not save without replacing an existing file", details: nil)) }
    }
  }

  private static func validRelayFileName(_ value: String) -> Bool {
    return !value.isEmpty && value != "." && value != ".." &&
      value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
      value.utf16.count <= 180 && value.utf8.count <= 220 &&
      value.rangeOfCharacter(from: .controlCharacters) == nil &&
      value.range(of: #"[\p{Cf}\p{Zl}\p{Zp}]"#, options: .regularExpression) == nil &&
      !value.contains("/") && !value.contains("\\")
  }

  private func readPhoneReceipt(_ args: [String: Any], scope: MozeDetachedScope?, result: @escaping FlutterResult) {
    guard args.count == 2, let id = args["id"] as? String, Self.validPhoneWorkspaceID(id),
          !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
          let ticket = args["requestId"] as? String, ticket.utf8.count == 36,
          UUID(uuidString: ticket) != nil else {
      result(FlutterError(code: "moze_request", message: "无效的跨端请求编号", details: nil))
      return
    }
    companionLock.lock()
    let port = controlPort
    guard let token = companionControlToken, receiptCount < 32,
          let url = URL(string: "http://127.0.0.1:\(port)/phone-relay/\(id)/result/\(ticket)") else {
      companionLock.unlock()
      result(FlutterError(code: "moze_request", message: "手机连接暂不可用", details: nil))
      return
    }
    receiptCount += 1
    companionLock.unlock()
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4.5)
    request.setValue(token, forHTTPHeaderField: "x-openmausbot-control-token")
    // 502 ignores this header and still returns its instantaneous pending reply.
    request.setValue("3500", forHTTPHeaderField: "x-moze-wait-ms")
    receiptSession.dataTask(with: request) { [weak self] data, response, error in
      let payload: [String: Any]?
      if error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
         let data, data.count <= 2 * 1024 * 1024 + 1024 {
        payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      } else {
        payload = nil
      }
      DispatchQueue.main.async {
        guard let self else {
          result(FlutterError(code: "bridge_closed", message: nil, details: nil))
          return
        }
        self.companionLock.lock()
        self.receiptCount -= 1
        let sameProcess = self.companionControlToken == token && self.controlPort == port
        self.companionLock.unlock()
        guard sameProcess, let payload else {
          result(FlutterError(code: "moze_request", message: "手机连接已变更或响应超时", details: nil))
          return
        }
        if let scope {
          result(scope.record("readPhoneRelay", value: payload, args: args))
        } else {
          result(payload)
        }
      }
    }.resume()
  }

  private func relayControl(_ method: String, args: [String: Any]) throws -> [String: Any] {
    guard let id = args["id"] as? String, Self.validPhoneWorkspaceID(id),
      !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
      throw Self.error("无效的手机设备")
    }
    let prefix = "/phone-relay/\(id)"
    switch method {
    case "requestPhoneRelay":
      guard let kind = args["kind"] as? String, kind.utf8.count <= 40,
        let body = args["body"] as? [String: Any],
        try JSONSerialization.data(withJSONObject: body).count <= 2 * 1024 * 1024 else {
        throw Self.error("无效的跨端请求")
      }
      var request: [String: Any] = ["v": 1, "kind": kind, "body": body]
      if let rawGrant = args["grantId"] {
        guard let grant = rawGrant as? String, grant.utf8.count == 36,
          grant.range(of: #"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"#,
                      options: .regularExpression) != nil else {
          throw Self.error("无效的设备授权标识")
        }
        request["grantId"] = grant
      }
      return try companionControlRequest("POST", prefix + "/request", body: request)
    case "disconnectMacPhoneRelay":
      return try companionControlRequest("POST", prefix + "/disconnect", body: ["v": 1])
    default:
      do {
        return try companionControlRequest("GET", prefix + "/state")
      } catch let relayFailure {
        // Distinguish a revoked device from an unavailable control process
        // only with fresh, readable pairing data. Never use lastSeen as proof.
        if let state = try? companionControlRequest("GET", "/state"),
           state["devicesUnreadable"] as? Bool != true,
           let devices = state["devices"] as? [[String: Any]],
           !devices.contains(where: {
             ($0["id"] as? String) == id && $0["pending"] as? Bool != true
           }) {
          return ["v": 1, "deviceId": id, "connected": false, "paired": false]
        }
        throw relayFailure
      }
    }
  }

  private func handle(_ method: String, args: [String: Any]) throws -> Any? {
    if ["readRelayOutbox", "writeRelayOutbox"].contains(method) {
      return try MozeOutbox.handle(method, args: args)
    }
    if method == "recordFrameTimings" {
      let file = URL(fileURLWithPath: "/tmp/moze-frame-timing.jsonl")
      var line = try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])
      line.append(0x0a)
      if FileManager.default.fileExists(atPath: file.path) {
        let output = try FileHandle(forWritingTo: file)
        try output.seekToEnd(); try output.write(contentsOf: line); try output.close()
      } else { try line.write(to: file, options: .atomic) }
      return true
    }
    if method == "getPrimaryCore" {
      return UserDefaults.standard.dictionary(forKey: "moze.primary-core.v1") ?? NSNull()
    }
    if method == "setPrimaryCore" {
      guard args["version"] as? Int == 1, let mode = args["mode"] as? String,
          ["phoneFirst", "computerFirst"].contains(mode) else { return false }
      var saved: [String: Any] = ["version": 1, "mode": mode]
      if let peer = args["peerId"], !(peer is NSNull) {
        guard let id = peer as? String, Self.validPhoneWorkspaceID(id) else { return false }
        saved["peerId"] = id
      }
      UserDefaults.standard.set(saved, forKey: "moze.primary-core.v1")
      return true
    }
    if ["requestPhoneRelay", "getPhoneRelayState", "disconnectMacPhoneRelay"].contains(method) {
      return try relayControl(method, args: args)
    }
    if method == "getPairedPhoneSnapshot" {
      guard let id = args["id"] as? String, Self.validPhoneWorkspaceID(id) else { return NSNull() }
      let response = try companionControlRequest("GET", "/phone-workspace/\(id)")
      guard let snapshot = response["snapshot"] as? [String: Any],
            snapshot["deviceId"] as? String == id,
            snapshot["v"] as? Int == 1 else { return NSNull() }
      return snapshot
    }
    try ready()
    switch method {
    case "setLanguage":
      UserDefaults.standard.set(args["language"] ?? "system", forKey: "moze.language"); return true
    case "setShowToolCalls": return try request("PUT", "/api/config", body: ["features": ["showToolCalls": args["enabled"] ?? false]])
    case "getActiveWorkspace", "setActiveWorkspace":
      return [
        "id": NSNull(),
        "mode": "local",
        "label": Host.current().localizedName ?? "Mac",
        "connected": false,
      ]
    case "getDeviceSnapshot": return try deviceSnapshot()
    case "reconnectBackend":
      try ready()
      let health = try request("GET", "/api/health")
      return ["ok": true, "version": health["version"] ?? NSNull(), "pid": health["pid"] ?? NSNull()]
    case "getPairingOffers": return try companionPairingOffers()
    case "getComputerDesktopState", "getComputerDesktopInfo":
      writeDesktopInfo()
      return hostDesktopState()
    case "requestComputerDesktopPermissions":
      desktopLock.lock(); let desktop = desktopServer; desktopLock.unlock()
      return desktop?.requestPermissions() ?? ["ok": false, "error": "内嵌桌面服务尚未启动"]
    case "openComputerDesktop": return openComputerDesktop(args)
    case "getPhoneAccessState":
      return try phoneAccessState(pairingOnly: args["pairingOnly"] as? Bool == true)
    case "renamePairedPhone":
      return try changePairedPhone(args, revoke: false)
    case "revokePairedPhone":
      return try changePairedPhone(args, revoke: true)
    case "setPhoneAccessEnabled":
      let enabled = args["enabled"] as? Bool == true
      UserDefaults.standard.set(enabled, forKey: "moze.phoneAccess.enabled")
      if enabled { try startPhoneCompanion() }
      else { stopPhoneCompanion() }
      return try phoneAccessState()
    case "createPairingOffer": return try createCompanionPairingOffer()
    case "cancelPairingOffer":
      let id = try key(args["id"])
      companionLock.lock(); let credential = pairingTokenByOfferID[id]; companionLock.unlock()
      guard let token = credential else { throw Self.error("配对二维码已过期，请刷新后重试") }
      _ = try companionControlRequest("DELETE", "/pairing?expectedToken=\(token)")
      companionLock.lock(); pairingTokenByOfferID.removeValue(forKey: id); companionLock.unlock()
      return nil
    case "revokeDeviceSession": _ = try request("DELETE", "/api/auth/sessions/\(key(args["id"]))"); return nil
    case "getHomeBoardPin": return UserDefaults.standard.dictionary(forKey: "moze.home.pin") ?? NSNull()
    case "setHomeBoardPin":
      if let pin = args["pin"] as? [String: Any] { UserDefaults.standard.set(pin, forKey: "moze.home.pin") }
      else { UserDefaults.standard.removeObject(forKey: "moze.home.pin") }
      return true
    case "getMozeLayoutConfig":
      return UserDefaults.standard.dictionary(forKey: "moze.layout.record") ?? NSNull()
    case "saveMozeLayoutConfig":
      guard let config = args["config"] as? [String: Any], config["version"] as? Int == 1 else { throw Self.error("布局配置无效") }
      var record = UserDefaults.standard.dictionary(forKey: "moze.layout.record") ?? [:]
      var history = record["history"] as? [[String: Any]] ?? []
      if let previous = record["config"] as? [String: Any] { history.append(previous); history = Array(history.suffix(20)) }
      record["config"] = config; record["history"] = history
      UserDefaults.standard.set(record, forKey: "moze.layout.record"); return true
    case "getHomeSnapshot": return try homeSnapshot()
    case "mozeStopRun":
      guard let turn = args["turnId"] as? String, !turn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            turn.utf16.count <= 200 else { throw Self.error("请刷新任务状态") }
      let response = try request("POST", "/api/bots/\(key(args["botId"]))/interrupt",
                                 body: ["threadId": try key(args["threadId"]), "turnId": turn])
      return response["ok"] as? Bool == true && response["outcome"] as? String != "already-stopped"
    case "mozeContinueRun":
      guard let mode = args["expectedApprovalMode"] as? String, ["ask", "full"].contains(mode),
            let receipt = args["sendId"] as? String, receipt.range(of: "^moze_[a-f0-9]{64}$", options: .regularExpression) != nil,
            let text = args["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.utf16.count <= 2000 else { throw Self.error("请刷新任务状态") }
      let response = try request("POST", "/api/bots/\(key(args["botId"]))/messages/guarded",
                                 body: ["threadId": try key(args["threadId"]), "sendId": receipt, "text": text,
                                        "expectedActiveLeafId": try key(args["expectedActiveLeafId"]), "expectedApprovalMode": mode])
      return response["ok"] as? Bool == true
    case "mozeWorkbench": return try request("POST", "/api/moze/workbench", body: args)
    case "getSurfaceSnapshot": return try surfaceSnapshot(args["surface"] as? String ?? "inbox", range: args["range"] as? String)
    case "getChatSnapshot": return try chatSnapshot(args)
    case "getChatModels":
      let instances = try request("GET", "/api/instances")["instances"] as? [[String: Any]] ?? []
      let readyInstances = instances.filter { instance in
        let state = (instance["snapshot"] as? [String: Any])?["state"] as? String
        return state == nil || state!.isEmpty || state == "available"
      }
      return readyInstances.flatMap { instance -> [[String: Any]] in
        let models = (instance["models"] as? [String: Any])?["options"] as? [[String: Any]] ?? []
        let caps = instance["capabilities"] as? [String: Any] ?? [:]
        return models.map { model in ["driverKind": instance["driverKind"] ?? "", "instanceId": instance["instanceId"] ?? "", "instanceLabel": instance["label"] ?? instance["driverKind"] ?? "", "modelId": model["id"] ?? "", "modelLabel": model["label"] ?? model["id"] ?? "", "variants": model["variants"] ?? [], "effortLevels": model["effortLevels"] ?? caps["effortLevels"] ?? []] }
      }
    case "getWebhooks": return try request("GET", "/api/webhooks")
    case "createWebhook": return try request("POST", "/api/webhooks", body: args["payload"] ?? [:])
    case "updateWebhook": return try request("PATCH", "/api/webhooks/\(key(args["id"]))", body: args["payload"] ?? [:])
    case "deleteWebhook": return try request("DELETE", "/api/webhooks/\(key(args["id"]))")
    case "getWebhookAddress": return try request("GET", "/api/webhooks/\(key(args["id"]))/address")
    case "testWebhook": return try request("POST", "/api/webhooks/\(key(args["id"]))/test", body: args["payload"] ?? [:])
    case "setRoutineEnabled":
      let id = try key(args["id"]); return try request("PATCH", "/api/routines/\(id)", body: ["enabled": args["enabled"] ?? false])
    case "saveRoutine":
      let id = args["id"] as? String; return try request(id == nil ? "POST" : "PATCH", id.map { "/api/routines/\(safe($0))" } ?? "/api/routines", body: args["payload"] ?? [:])
    case "runRoutine": return try request("POST", "/api/routines/\(key(args["id"]))/run", body: [:])
    case "cancelRoutineRun": return try request("POST", "/api/routine-runs/\(key(args["id"]))/cancel", body: [:])
    case "markInboxRowRead": return try request("POST", "/api/inbox/\(key(args["id"]))/read", body: [:])
    case "markAllInboxRead": return try request("POST", "/api/inbox/read-all", body: [:])
    case "createBot":
      let created = try request("POST", "/api/bots", body: ["name": args["name"] ?? "New Bot"])
      return ((created["bot"] as? [String: Any]) ?? created)["id"]
    case "createChatThread":
      if let group = args["groupId"] as? String, !group.isEmpty { return try request("POST", "/api/groups/\(key(group))/tasks", body: [:]) }
      return try request("POST", "/api/bots/\(key(args["botId"]))/tasks", body: [:])
    case "sendChatMessage":
      let thread = try key(args["threadId"]), group = args["groupId"] as? String ?? ""
      let bot = args["botId"] as? String ?? "", sendId = try key(args["sendId"])
      guard (args["sendWorkspace"] as? String) == "local", group.isEmpty != bot.isEmpty,
            (16...80).contains(sendId.count), let text = args["text"] as? String,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw Self.error("请重新打开会话后发送。")
      }
      let goal = args["goal"] as? Bool == true
      var body: [String: Any] = ["threadId": thread, "text": text, "sendId": sendId, "mode": goal ? "goal" : "chat"]
      if let ref = args["replyToId"] as? String, !ref.isEmpty { body["replyToId"] = ref }
      if let raw = args["followUp"] {
        guard group.isEmpty, !goal, let mode = raw as? String, ["queue", "steer"].contains(mode)
        else { throw Self.error("此会话不支持指定的追加模式。") }
        body["followUp"] = mode
      }
      let path = group.isEmpty ? "/api/bots/\(try key(bot))/messages" : "/api/groups/\(try key(group))/messages"
      let receipt = try request("POST", path, body: body)
      guard receipt["ok"] as? Bool == true, receipt["threadId"] as? String == thread else {
        throw Self.error("发送结果待确认，请核对会话。")
      }
      return receipt
    case "steerQueuedChatMessage":
      guard (args["sendWorkspace"] as? String) == "local", (args["botId"] as? String ?? "").isEmpty, args["text"] == nil else {
        throw Self.error("群聊目标不一致。")
      }
      let group = try key(args["groupId"]), thread = try key(args["threadId"]), queue = try key(args["queueId"])
      return try request("POST", "/api/groups/\(group)/queue/\(queue)/steer", body: ["threadId": thread])
    case "stopChat":
      let group = args["groupId"] as? String ?? ""
      return try request("POST", group.isEmpty ? "/api/bots/\(key(args["botId"]))/interrupt" : "/api/groups/\(key(group))/interrupt", body: ["threadId": try key(args["threadId"])])
    case "chatThreadAction": return try chatAction(args)
    case "getBotEditData":
      let response = try request("GET", "/api/bots/\(key(args["botId"]))")
      return (response["bot"] as? [String: Any]) ?? response
    case "patchBotDetails": _ = try request("PATCH", "/api/bots/\(key(args["botId"]))", body: args["fields"] ?? [:]); return true
    case "patchBotAvatar":
      let botId = try key(args["botId"])
      var update = args["fields"] as? [String: Any] ?? [:]
      let imageBytes: Data? = (args["imageBytes"] as? FlutterStandardTypedData)?.data ?? (args["imageBytes"] as? Data)
      if let imageBytes, !imageBytes.isEmpty {
        let mime = (args["imageMime"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (args["imageName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let uploaded = try uploadBytes(
          imageBytes,
          mime: (mime?.isEmpty == false ? mime! : "image/png"),
          name: (name?.isEmpty == false ? name! : "bot-avatar.png"),
          image: true
        )
        update["avatarUrl"] = uploaded["path"] ?? ""
      }
      if args["removeImage"] as? Bool == true {
        update["avatarUrl"] = NSNull()
      }
      _ = try request("PATCH", "/api/bots/\(botId)", body: update)
      return true
    case "setBotSidebarHidden": _ = try request("PATCH", "/api/bots/\(key(args["botId"]))", body: ["sidebarHidden": args["hidden"] ?? false]); return true
    case "listHiddenBots":
      let bots = try request("GET", "/api/bots")["bots"] as? [[String: Any]] ?? []
      return bots.filter { ($0["hidden"] as? Bool == true) || ($0["sidebarHidden"] as? Bool == true) }
    case "deleteBot": _ = try request("DELETE", "/api/bots/\(key(args["botId"]))"); return true
    case "getBotModelCatalog": return try request("GET", "/api/instances")
    case "setChatFusion":
      let thread = try key(args["threadId"]), bot = try key(args["botId"])
      _ = try request("PATCH", "/api/bots/\(bot)/tasks/\(thread)", body: ["fusion": args["fusion"] ?? [:]])
      return nil
    case "setChatModel":
      let thread = try key(args["threadId"]), bot = try key(args["botId"])
      var selection: [String: Any] = ["instanceId": args["instanceId"] ?? "", "model": args["model"] ?? ""]
      for keyName in ["variant", "effort"] { if let value = args[keyName] as? String, !value.isEmpty { selection[keyName] = value } }
      _ = try request("PATCH", "/api/bots/\(bot)/tasks/\(thread)", body: ["modelSelection": selection]); return true
    case "getAllFilesAccess": return true
    case "requestAllFilesAccess": return false
    case "resolveBackendUrl":
      let rawPath = (args["path"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      return rawPath.isEmpty ? base : "\(base)/\(rawPath)"
    case "getAboutInfo": return try aboutInfo()
    case "getAiSettings": return try aiSettings(refresh: args["refresh"] as? Bool == true)
    case "saveAiProviderKey":
      let id = args["instanceId"] as? String ?? ""
      let value = (args["value"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !value.isEmpty, value.count <= 512 else { throw Self.error("API 密钥无效") }
      return try saveProviderConfigKey(instanceId: id, value: value)
    case "clearAiProviderKey":
      let id = args["instanceId"] as? String ?? ""
      return try saveProviderConfigKey(instanceId: id, value: "")
    case "getProviderKeyPool": return try providerKeyPool(args)
    case "addProviderKey": return try addProviderKey(args)
    case "updateProviderKey": return try updateProviderKey(args)
    case "deleteProviderKey": return try deleteProviderKey(args)
    case "testProviderKey": return try testProviderKey(args)
    case "setProviderKeyStrategy": return try setProviderKeyStrategy(args)
    case "saveDefaultModel": return try saveDefaultModel(args)
    case "saveIuiFrequency":
      let value = args["value"] as? String ?? ""
      _ = try request("PUT", "/api/config", body: ["ui": ["iuiFrequency": value]])
      return true
    case "getVaultSettings": return try vaultSettings()
    case "saveVaultSecret":
      let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let value = args["value"] as? String ?? ""
      guard !name.isEmpty, !value.isEmpty else { throw Self.error("名称和凭据值不能为空") }
      _ = try request("POST", "/api/vault/secrets", body: ["name": name, "value": value, "bots": "all"])
      return NSNull()
    case "deleteVaultSecret":
      let id = args["id"] as? String ?? ""
      guard !id.isEmpty else { throw Self.error("缺少凭据编号") }
      _ = try request("DELETE", "/api/vault/secrets/\(safe(id))")
      return NSNull()
    case "getFeatures": return try featuresSnapshot()
    case "saveFeature": return try saveFeature(args)
    case "saveSuperBrainSettings": return try saveSuperBrainSettings(args)
    case "connectedAppsAction":
      func encode(_ value: [String: Any]) -> String {
        guard let bytes = try? JSONSerialization.data(withJSONObject: value) else { return "{\"ok\":false}" }
        return String(decoding: bytes, as: UTF8.self)
      }
      guard let operation = args["operation"] as? String, let fields = args["arguments"] as? String,
            let plan = MozeConnectedApps.plan(operation, fields) else { return encode(["ok":false,"code":"invalid"]) }
      do {
        let owner = try token()
        let caller = try performRequest("GET","/api/auth/session",body:nil,token:owner)
        let identity = caller.payload
        guard caller.status == 200, identity["kind"] as? String == "session",
              identity["via"] as? String == "bearer", (identity["scopes"] as? [String])?.contains("admin") == true
        else { return encode(["ok":false,"code":"denied"]) }
        if operation == "mcpEdit", let body=plan.body, MozeConnectedApps.keeping(body) {
          let current = try performRequest("GET","/api/mcp/servers",body:nil,token:owner)
          let name = plan.path.split(separator:"/").last.map(String.init)
          let servers = current.payload["servers"] as? [[String:Any]] ?? []
          guard current.status==200, let previous=servers.first(where:{$0["name"] as? String == name}),
                MozeConnectedApps.sameTarget(body,previous) else {
            return encode(["ok":false,"code":"mcp_target_changed"])
          }
        }
        let response = try performRequest(plan.method,plan.path,body:plan.body,token:owner)
        let link = (200..<300).contains(response.status) ? MozeConnectedApps.external(response.payload,plan,serverPort:Int(localPort)) : nil
        if (200..<300).contains(response.status), link == nil,
           plan.browser == "url" ||
             (plan.browser == "verificationUrl" && response.payload["state"] as? String == "signing-in") ||
             (plan.browser == "auth.authorizationUrl" && (response.payload["auth"] as? [String:Any])?["phase"] as? String == "waiting") {
          return encode(["ok":false,"code":"browser"])
        }
        var payload = MozeConnectedApps.reply(response.status,response.payload,plan)
        if let link {
          // Gecko/Chromium/Safari only; never load a provider inside Moze.
          let opened = DispatchQueue.main.sync { NSWorkspace.shared.open(link) }
          payload["opened"] = opened
        }
        return encode(payload)
      } catch {
        return encode(["ok":false,"code":"unavailable"])
      }
    case "getAdvancedSettings": return try advancedSettings()
    case "setAdvancedMode":
      let enabled = args["enabled"] as? Bool == true
      UserDefaults.standard.set(enabled, forKey: "moze.advanced")
      _ = try? request("PUT", "/api/window-prefs", body: ["values": ["appearance.advanced": enabled]])
      return ["ok": true, "advanced": enabled]
    case "saveContextEngine": return try saveContextEngine(args)
    case "getUsageTraces": return try usageTraces(args)
    case "getUsageTraceDetail": return try usageTraceDetail(args)
    case "exportUsageCsv": return try exportUsageCsv()
    case "saveUsageBudget": return try saveUsageBudget(args)
    case "createRoom":
      let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let description = args["description"] as? String ?? ""
      let members = args["memberIds"] as? [String] ?? []
      _ = try request("POST", "/api/groups", body: ["name": name, "description": description, "memberIds": members])
      return NSNull()
    case "updateRoom": return try updateRoom(args)
    case "deleteRoom":
      _ = try request("DELETE", "/api/groups/\(key(args["roomId"]))")
      return true
    case "mutateWorkspaceFile": return try mutateWorkspaceFile(args)
    case "renameWorkspaceFile": return try renameWorkspaceFile(args)
    case "deleteWorkspaceFile": return try deleteWorkspaceFile(args)
    case "shareWorkspaceFile": return try shareWorkspaceFile(args)
    case "openFile": return try openWorkspaceFile(args)
    case "readFilePreview": return try readWorkspaceFilePreview(args)
    case "getChatDraft":
      return readChatDraft("moze.chatDraft", args) ?? ""
    case "saveChatDraft":
      UserDefaults.standard.set(args["text"] as? String ?? "", forKey: chatDraftKey("moze.chatDraft", args))
      return NSNull()
    case "getChatAttachmentsDraft":
      if let raw = readChatDraft("moze.chatAttachDraft", args),
         let data = raw.data(using: .utf8),
         let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
        return list
      }
      return []
    case "saveChatAttachmentsDraft":
      let items = args["attachments"] as? [[String: Any]] ?? []
      if let data = try? JSONSerialization.data(withJSONObject: items),
         let raw = String(data: data, encoding: .utf8) {
        UserDefaults.standard.set(raw, forKey: chatDraftKey("moze.chatAttachDraft", args))
      }
      return NSNull()
    case "getChatDraftThumbnail":
      return try chatDraftThumbnail(path: args["path"] as? String ?? "")
    case "searchMessages": return try searchMessages(query: args["query"] as? String ?? "")
    case "respondChatCard": return try respondChatCard(args)
    case "dismissChatCard": return try dismissChatCard(args)
    case "pressChatWidget": return try pressChatWidget(args)
    case "getWidgetState": return try widgetState(keyName: args["key"] as? String ?? "")
    case "saveWidgetState":
      return try saveWidgetState(keyName: args["key"] as? String ?? "", state: args["state"] as? [String: Any] ?? [:])
    case "getWidgetPayload": return try widgetPayload(id: args["id"] as? String ?? "")
    case "getChatAppDocument": return try chatAppDocument(args)
    case "openIuiHtml": return try openIuiHtml(args)
    case "openExternalUrl": return try openExternalUrl(raw: args["url"] as? String ?? "")
    case "localLlmStatus": return try localLlmStatus()
    case "localLlmStart": return try startLocalLlm(modelPath: args["modelPath"] as? String, ctxSize: (args["ctxSize"] as? NSNumber)?.intValue)
    case "localLlmStop":
      stopLocalLlm()
      return try localLlmStatus()
    case "localLlmImportModel": return try importLocalLlmModel()
    case "localLlmDeleteModel": return try deleteLocalLlmModel(path: args["modelPath"] as? String ?? "")
    case "openRoute":
      // Navigation within Flutter handles routes directly when possible.
      return NSNull()
    case "openMessage":
      return NSNull()
    default: throw BridgeError.notImplemented
    }
  }

  private func homeSnapshot() throws -> [String: Any] {
    let raw = try request("GET", "/api/bots"); let bots = raw["bots"] as? [[String: Any]] ?? []
    let routine = try? request("GET", "/api/routines"); let routines = routine?["routines"] as? [[String: Any]] ?? []
    let now = Date(); let start = Calendar.current.startOfDay(for: now)
    let queryDate = ISO8601DateFormatter(); queryDate.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let usage = try? request("GET", "/api/usage?from=\(safe(queryDate.string(from: start)))&to=\(safe(queryDate.string(from: now)))")
    let instances = (try? request("GET", "/api/instances")["instances"] as? [[String: Any]]) ?? []
    let engineCount = instances.filter { (($0["snapshot"] as? [String: Any])?["state"] as? String) == "available" }.count
    let cfg = try? request("GET", "/api/config")
    let threads = bots.flatMap { bot -> [[String: Any]] in
      (bot["tasks"] as? [[String: Any]] ?? []).map { thread in
        ["threadId": thread["threadId"] ?? "", "botId": bot["id"] ?? "", "botName": bot["name"] ?? "", "title": thread["title"] ?? "", "unread": thread["unread"] ?? false, "busy": thread["busy"] ?? false, "updatedAt": thread["updatedAt"] ?? 0]
      }
    }
    let rows = bots.map { bot -> [String: Any] in
      let latest = (bot["tasks"] as? [[String: Any]])?.first ?? [:]
      return ["id": bot["id"] ?? "", "name": bot["name"] ?? "", "initials": String((bot["name"] as? String ?? "M").prefix(1)), "subtitle": latest["title"] ?? bot["description"] ?? "", "working": bot["busy"] ?? false, "unread": bot["unread"] ?? 0, "threadId": latest["threadId"] ?? NSNull(), "lastActivityAt": latest["updatedAt"] ?? bot["createdAt"] ?? 0, "color": bot["color"] ?? "blue", "routineCount": routines.filter { ($0["botId"] as? String) == (bot["id"] as? String) }.count, "avatarUrl": bot["avatarUrl"] ?? NSNull()]
    }
    let features = cfg?["features"] as? [String: Any]
    return ["bots": rows, "threads": threads, "unreadCount": raw["unreadCount"] ?? 0, "engines": engineCount, "todayTokens": (usage?["total"] as? [String: Any])?["tokens"] ?? NSNull(), "running": true, "loading": false, "showToolCalls": features?["showToolCalls"] ?? false]
  }

  private func deviceSnapshot() throws -> [String: Any] {
    let health = try request("GET", "/api/health")
    let instanceRows = try request("GET", "/api/instances")["instances"] as? [[String: Any]] ?? []
    let sessionValue = (try? request("GET", "/api/auth/sessions")) ?? [:]
    let currentSession = sessionValue["current"] as? String
    let sessions = (sessionValue["sessions"] as? [[String: Any]] ?? []).map { row -> [String: Any] in
      var item = row
      item["current"] = (row["id"] as? String) == currentSession
      return item
    }
    let engines = instanceRows.map { row -> [String: Any] in
      let snapshot = row["snapshot"] as? [String: Any] ?? [:]
      let models = row["models"] as? [String: Any] ?? [:]
      let state = snapshot["state"] as? String ?? "unknown"
      return ["instanceId": row["instanceId"] ?? "", "name": row["displayName"] ?? row["instanceId"] ?? "Engine", "state": state, "ready": state == "ready" || state == "available", "reason": snapshot["reason"] ?? NSNull(), "models": (models["options"] as? [Any])?.count ?? 0]
    }
    let host = ProcessInfo.processInfo.hostName
    let displayHost = Host.current().localizedName ?? host
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return [
      "platform": "macOS", "manufacturer": "Apple", "model": displayHost,
      "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
      "android": ProcessInfo.processInfo.operatingSystemVersionString, "sdk": "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
      "workspace": "Mac-local isolated workspace", "address": "http://127.0.0.1:\(localPort)",
      "version": health["version"] ?? NSNull(),
      "ports": ["server": localPort, "harness": NSNull(), "deviceBridge": NSNull(), "webBridge": NSNull()],
      "engines": engines, "enginesError": NSNull(), "sessions": sessions,
    ]
  }

  private func surfaceSnapshot(_ name: String, range: String? = nil) throws -> [String: Any] {
    switch name {
    case "inbox":
      let inbox = try request("GET", "/api/inbox")
      let bots = (try? request("GET", "/api/bots")) ?? [:]
      var conversations: [[String: Any]] = []
      for bot in (bots["bots"] as? [[String: Any]] ?? []) {
        let botId = bot["id"] as? String ?? ""
        let botName = bot["name"] as? String ?? "Bot"
        for task in (bot["tasks"] as? [[String: Any]] ?? []) {
          conversations.append([
            "ownerKind": "bot",
            "ownerId": botId,
            "ownerName": botName,
            "botId": botId,
            "groupId": "",
            "threadId": task["threadId"] ?? "",
            "title": task["title"] ?? "",
            "unread": task["unread"] ?? false,
            "working": task["busy"] ?? false,
            "updatedAt": task["updatedAt"] ?? 0,
            "routineRunId": task["routineRunId"] ?? NSNull(),
          ])
        }
      }
      conversations.sort {
        (($0["updatedAt"] as? NSNumber)?.doubleValue ?? 0) > (($1["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
      }
      return [
        "loading": false,
        "error": NSNull(),
        "unreadCount": inbox["unreadCount"] ?? 0,
        "needsYou": inbox["needsYou"] ?? [],
        "activity": inbox["activity"] ?? [],
        "conversations": conversations,
      ]
    case "routines":
      var res = try request("GET", "/api/routines")
      res["loading"] = false
      res["deviceTimeZone"] = TimeZone.current.identifier
      return res
    case "rooms":
      return try roomsSnapshot()
    case "files":
      return try filesSnapshot()
    case "usage":
      return try usageSurfaceSnapshot(range: range)
    default:
      return try request("GET", "/api/\(safe(name))")
    }
  }
  private func chatSnapshot(_ args: [String: Any]) throws -> [String: Any] {
    let botId = args["botId"] as? String ?? "", groupId = args["groupId"] as? String ?? ""
    var threadId = args["threadId"] as? String ?? ""
    if threadId.isEmpty {
      let owner = try request("GET", groupId.isEmpty ? "/api/bots/\(key(botId))" : "/api/groups/\(key(groupId))")
      let item = (owner["bot"] as? [String: Any]) ?? (owner["group"] as? [String: Any]) ?? owner
      threadId = (item["threadId"] as? String) ?? ((item["tasks"] as? [[String: Any]])?.first?["threadId"] as? String) ?? ""
    }
    guard !threadId.isEmpty else { return ["ownerName": args["botName"] ?? "Chat", "botId": botId, "groupId": groupId, "threadId": "", "messages": [], "hasMore": false, "live": ["busy": false], "bot": [:]] }
    let thread = try key(threadId); let page = try request("GET", "/api/threads/\(thread)/messages?limit=80")
    let owner = (try? request("GET", groupId.isEmpty ? "/api/bots/\(safe(botId))" : "/api/groups/\(safe(groupId))")) ?? [:]
    let item = (owner["bot"] as? [String: Any]) ?? (owner["group"] as? [String: Any]) ?? owner
    let tasks = (item["tasks"] as? [[String: Any]]) ?? []
    let task = tasks.first { $0["threadId"] as? String == threadId } ?? [:]
    let selection = (task["modelSelection"] ?? item["modelSelection"]) as? [String: Any] ?? [:]
    let usage = (task["usage"] as? [String: Any])?["context"] as? [String: Any] ?? [:]
    var snapshot: [String: Any] = ["ownerName": args["botName"] ?? item["name"] ?? "Chat", "botId": botId, "groupId": groupId, "threadId": thread, "messages": page["messages"] ?? [], "hasMore": page["hasMore"] ?? false, "activeLeafId": page["activeLeafId"] ?? NSNull(), "live": ["busy": item["busy"] ?? false], "bot": item]
    snapshot["threads"] = tasks
    snapshot["engine"] = (selection["model"] as? String)?.split(separator: "/").last.map(String.init) ?? selection["instanceId"] as? String
    snapshot["modelId"] = selection["model"]
    snapshot["modelInstanceId"] = selection["instanceId"]
    snapshot["modelEffort"] = selection["effort"]
    snapshot["modelVariant"] = selection["variant"]
    snapshot["busy"] = task["busy"] ?? item["busy"]
    snapshot["fusion"] = task["fusion"]
    snapshot["contextTokens"] = usage["tokens"]
    snapshot["contextWindow"] = usage["window"]
    // Missing configuration is not a request to turn the preference off.
    if let config = try? request("GET", "/api/config"),
       let features = config["features"] as? [String: Any],
       let visible = features["showToolCalls"] as? Bool {
      snapshot["showToolCalls"] = visible
    }
    return snapshot
  }
  private func chatAction(_ args: [String: Any]) throws -> [String: Any] {
    let action = args["action"] as? String ?? ""; let thread = try key(args["threadId"])
    switch action {
    case "rename", "pin", "archive", "unarchive":
      var body: [String: Any] = [:]
      if action == "rename" { body["title"] = args["title"] ?? "" }
      if action == "pin" { body["pinned"] = args["pinned"] ?? true }
      if action == "archive" { body["archivedAt"] = Int(Date().timeIntervalSince1970 * 1000) }
      if action == "unarchive" { body["archivedAt"] = NSNull() }
      let group = args["groupId"] as? String ?? ""
      _ = try request("PATCH", group.isEmpty ? "/api/bots/\(key(args["botId"]))/tasks/\(thread)" : "/api/groups/\(key(group))/tasks/\(thread)", body: body); return ["threadId": thread, "deleted": false]
    case "delete":
      let group = args["groupId"] as? String ?? ""
      _ = try request("DELETE", group.isEmpty ? "/api/bots/\(key(args["botId"]))/tasks/\(thread)" : "/api/groups/\(key(group))/tasks/\(thread)"); return ["threadId": thread, "deleted": true]
    case "export": return try request("GET", "/api/threads/\(thread)/export?format=markdown")
    default: throw Self.error("这个会话操作暂不支持")
    }
  }
  private func handleBoard(_ method: String, args: [String: Any]) throws -> Any? {
    try ready()
    let base = "/api/moze/boards"
    switch method {
    case "list":
      if let thread = args["threadId"] as? String { return try request("GET", base + "?threadId=" + safe(thread)) }
      return try request("GET", base)
    case "create": return try request("POST", base, body: args["payload"] ?? [:])
    case "get": return try request("GET", base + "/" + key(args["boardId"]))
    case "changes": return try request("GET", base + "/\(key(args["boardId"]))/changes?after=\(args["after"] ?? 0)")
    case "edit": return try request("PATCH", base + "/\(key(args["boardId"]))", body: args["payload"] ?? [:])
    case "putBlock": return try request("PUT", base + "/\(key(args["boardId"]))/blocks/\(key(args["blockId"]))", body: args["payload"] ?? [:])
    case "removeBlock": return try request("DELETE", base + "/\(key(args["boardId"]))/blocks/\(key(args["blockId"]))")
    case "delete": return try request("DELETE", base + "/\(key(args["boardId"]))")
    case "getUsage": return try request("GET", "/api/moze/opencode-go/usage?refresh=\((args["refresh"] as? Bool == true) ? 1 : 0)")
    case "vpsConfig": return try request("GET", "/api/moze/vps-sites/config")
    case "saveVpsConfig": return try request("PUT", "/api/moze/vps-sites/config", body: args["payload"] ?? [:])
    case "vpsOverview": return try request("GET", "/api/moze/vps-sites/overview")
    case "vpsSiteAction": return try request("POST", "/api/moze/vps-sites/\(try key(args["slug"]))/action", body: args["payload"] ?? [:])
    case "vpsSiteLogs":
      let lines = (args["lines"] as? NSNumber)?.intValue ?? 80
      return try request("GET", "/api/moze/vps-sites/\(try key(args["slug"]))/logs?lines=\(lines)")
    case "vpsSiteDelete": return try request("DELETE", "/api/moze/vps-sites/\(try key(args["slug"]))")
    case "localLlmConfig": return try request("GET", "/api/moze/local-llm/config")
    case "localLlmSaveConfig": return try request("PUT", "/api/moze/local-llm/config", body: args["payload"] ?? [:])
    case "localLlmHumanize": return try request("POST", "/api/moze/local-llm/humanize", body: args["payload"] ?? [:])
    case "localLlmHumanizeMessage": return try request("POST", "/api/moze/local-llm/messages/humanize", body: args["payload"] ?? [:])
    case "localLlmRevertMessage": return try request("POST", "/api/moze/local-llm/messages/revert", body: args["payload"] ?? [:])
    case "openLink":
      _ = try openExternalUrl(raw: args["url"] as? String ?? "")
      return NSNull()
    case "openAttachment":
      let downloaded = try downloadBoardAttachment(args)
      let dest = try saveUnique(downloaded.data, name: downloaded.name, base: supportDirectory(), folder: "previews")
      DispatchQueue.main.async { NSWorkspace.shared.open(dest) }
      return NSNull()
    case "saveAttachment":
      let downloaded = try downloadBoardAttachment(args)
      let downloads = try FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        ?? supportDirectory().appendingPathComponent("exports", isDirectory: true)
      let dest = try saveUnique(downloaded.data, name: downloaded.name, base: downloads, folder: "Moze")
      DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
      return true
    case "thumbnail":
      let downloaded = try downloadBoardAttachment(args)
      guard let thumb = makeBoardThumbnail(data: downloaded.data, mime: downloaded.mime, name: downloaded.name) else {
        return NSNull()
      }
      return FlutterStandardTypedData(bytes: thumb)
    default: throw BridgeError.notImplemented
    }
  }

  private func connectEvents() {
    guard eventSink != nil else { return }
    DispatchQueue.global(qos: .utility).async {
      do {
        try self.ready()
        var components = URLComponents(url: self.baseURL.appendingPathComponent("api/events"), resolvingAgainstBaseURL: false)!
        var query = [URLQueryItem(name: "frames", value: "thread"), URLQueryItem(name: "screens", value: "off"), URLQueryItem(name: "window", value: "1")]
        if let cursor = UserDefaults.standard.string(forKey: "moze.events.cursor"), !cursor.isEmpty { query.append(URLQueryItem(name: "since", value: cursor)) }
        components.queryItems = query
        var req = URLRequest(url: components.url!); req.timeoutInterval = 86_400
        req.setValue("text/event-stream", forHTTPHeaderField: "accept")
        let task = self.session.dataTask(with: req)
        self.streamTask = task; task.resume()
      } catch {
        DispatchQueue.main.async { self.eventSink?(["kind": "connection", "connected": false, "detail": "连接本机工作区失败"]) }
        self.scheduleReconnect()
      }
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    streamBuffer.removeAll(keepingCapacity: true)
    DispatchQueue.main.async { self.eventSink?(["kind": "connection", "connected": (response as? HTTPURLResponse)?.statusCode == 200]) }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    streamBuffer.append(data)
    let delimiter = Data([10, 10])
    while let range = streamBuffer.range(of: delimiter) {
      let frame = streamBuffer.subdata(in: streamBuffer.startIndex..<range.lowerBound)
      streamBuffer.removeSubrange(streamBuffer.startIndex..<range.upperBound)
      guard let text = String(data: frame, encoding: .utf8) else { continue }
      let payload = text.split(separator: "\n").compactMap { line -> String? in
        let value = String(line); return value.hasPrefix("data:") ? String(value.dropFirst(5)).trimmingCharacters(in: .whitespaces) : nil
      }.joined(separator: "\n")
      guard let bytes = payload.data(using: .utf8), var event = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { continue }
      if let cursor = event["cursor"] as? String { UserDefaults.standard.set(cursor, forKey: "moze.events.cursor") }
      if event["kind"] as? String == "runtime", var inner = event["event"] as? [String: Any] {
        inner["observedAt"] = Int(Date().timeIntervalSince1970 * 1000); event["event"] = inner
      }
      DispatchQueue.main.async {
        self.eventSink?(event)
        MozeDesktopTools.shared.relay(event)
      }
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard task === streamTask else { return }
    streamTask = nil
    guard eventSink != nil else { return }
    DispatchQueue.main.async { self.eventSink?(["kind": "connection", "connected": false, "detail": error == nil ? "连接已断开" : "正在重连"]) }
    scheduleReconnect()
  }

  private func scheduleReconnect() {
    guard eventSink != nil else { return }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.2) { if self.eventSink != nil && self.streamTask == nil { self.connectEvents() } }
  }

  // MARK: - Channel Parity Helpers

  private static let keyEntries: [(instanceId: String, credentialName: String, section: String, label: String)] = [
    ("opencodeGo", "opencodeGoApiKey", "opencodeGo", "OpenCode"),
    ("deepseek", "deepseekApiKey", "deepseek", "DeepSeek"),
    ("openai", "openaiApiKey", "openai", "OpenAI"),
    ("anthropic", "anthropicApiKey", "anthropic", "Claude (Anthropic)"),
    ("openrouter", "openrouterApiKey", "openrouter", "OpenRouter"),
    ("xaiApi", "xaiApiKey", "xai", "xAI (Grok)"),
    ("mistral", "mistralApiKey", "mistral", "Mistral"),
    ("cerebras", "cerebrasApiKey", "cerebras", "Cerebras"),
    ("groq", "groqApiKey", "groq", "Groq"),
    ("greenference", "greenferenceApiKey", "greenference", "Greenference"),
    ("modelgo", "modelgoApiKey", "modelgo", "ModelGo"),
    ("meta", "metaApiKey", "meta", "Meta"),
    ("openaiCompat", "openaiCompatApiKey", "openaiCompat", "OpenAI-compatible"),
  ]

  private static let engineKeyAliases: [String: String] = [
    "claude": "anthropic",
    "codex": "openai",
    "chatgpt": "openai",
    "droid": "openai",
    "commandCode": "openai",
    "grok": "xaiApi",
  ]

  private func keyEntryFor(_ instanceId: String) -> (instanceId: String, credentialName: String, section: String, label: String)? {
    let resolved = Self.engineKeyAliases[instanceId] ?? instanceId
    return Self.keyEntries.first { $0.instanceId == resolved || $0.section == resolved }
  }

  private func sectionFor(_ args: [String: Any]) -> String {
    let raw = ((args["section"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
      ?? ((args["instanceId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    return keyEntryFor(raw)?.section ?? raw
  }

  private func userWorkspaceRoot() throws -> URL {
    let base = try supportDirectory()
    let dir = try scopedFolder(base, ["workspaces", "default"], create: true)
    Darwin.close(dir)
    return base.appendingPathComponent("workspaces/default", isDirectory: true).standardizedFileURL
  }

  private func dataWorkspaceRoot() throws -> URL {
    let dir = try supportDirectory().appendingPathComponent("workspace-phone", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.standardizedFileURL
  }

  // MARK: - Exclusive file publication
  // Resolve every component relative to an open, trusted directory. No check-
  // then-replace window, no path-based cleanup of another writer's file.
  private func scopedFolder(_ base: URL, _ parts: [String], create: Bool = false) throws -> Int32 {
    var fd = Darwin.open(base.path, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_RDONLY)
    guard fd >= 0 else { throw Self.error("目录不可用，请重新打开文件列表。") }
    do {
      for part in parts {
        guard !part.isEmpty, part != ".", part != "..", !part.contains("/"), !part.contains("\0") else {
          throw Self.error("文件夹路径无效。")
        }
        if create, Darwin.mkdirat(fd, part, 0o700) != 0, errno != EEXIST {
          throw saveError(errno)
        }
        let next = Darwin.openat(fd, part, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_RDONLY)
        guard next >= 0 else { throw Self.error("目录不可用，请检查权限和符号链接。") }
        Darwin.close(fd)
        fd = next
      }
      return fd
    } catch {
      Darwin.close(fd)
      throw error
    }
  }

  private func saveError(_ code: Int32) -> NSError {
    if code == ENOSPC || code == EDQUOT {
      return NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                     userInfo: [NSLocalizedDescriptionKey: "磁盘空间不足，请释放空间后重试。"])
    }
    return Self.error("文件保存失败，请检查权限和可用空间。")
  }

  private func safeLeaf(_ name: String) -> String {
    let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
    let cleaned = name.components(separatedBy: invalid).joined(separator: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.isEmpty || cleaned == "." || cleaned == ".." { return "file" }
    return cleaned.hasPrefix(".") ? "file" + cleaned : cleaned
  }

  private func numberedFile(_ name: String, index: Int) -> String {
    let parts = name as NSString
    let ext = parts.pathExtension
    let suffix = index == 0 ? "" : (index < 128 ? " (\(index))" : "-\(UUID().uuidString)")
    let ending = suffix + (ext.isEmpty || ext.utf8.count > 80 ? "" : "." + ext)
    var stem = ext.utf8.count > 80 ? name : parts.deletingPathExtension
    while stem.utf8.count + ending.utf8.count > 255 { stem.removeLast() }
    return (stem.isEmpty ? "file" : stem) + ending
  }

  private func writeAll(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) throws {
    guard let start = bytes.baseAddress else { return }
    var offset = 0
    while offset < bytes.count {
      let n = Darwin.write(fd, start.advanced(by: offset), min(bytes.count - offset, 256 * 1024))
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { throw saveError(errno) }
      offset += n
    }
  }

  // The only mutation of an existing name is the kernel refusing EEXIST.
  // Returning nil from the writer suppresses a duplicate in the same batch.
  private func publishFile(in dir: Int32, name: String,
                           writeBody: (Int32) throws -> Bool) throws -> String? {
    let partial = ".moze-\(UUID().uuidString).part"
    let fd = Darwin.openat(dir, partial, O_CREAT | O_EXCL | O_CLOEXEC | O_WRONLY | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw saveError(errno) }
    var closed = false, published = false
    defer {
      if !closed { Darwin.close(fd) }
      if !published { Darwin.unlinkat(dir, partial, 0) }
    }
    guard try writeBody(fd) else { return nil }
    guard Darwin.fsync(fd) == 0 else { throw saveError(errno) }
    closed = true
    guard Darwin.close(fd) == 0 else { throw saveError(errno) }
    for index in 0...128 {
      let target = numberedFile(name, index: index)
      if Darwin.renameatx_np(dir, partial, dir, target, UInt32(RENAME_EXCL)) == 0 {
        published = true
        return target
      }
      guard errno == EEXIST else { throw saveError(errno) }
    }
    throw Self.error("同名文件过多，请更换文件名。")
  }

  private func saveUnique(_ data: Data, name: String, base: URL, folder: String) throws -> URL {
    let fd = try scopedFolder(base, [folder], create: true)
    defer { Darwin.close(fd) }
    let result = try publishFile(in: fd, name: safeLeaf(name)) { target in
      try data.withUnsafeBytes { try writeAll(target, $0) }
      return true
    }
    guard let leaf = result else { throw Self.error("文件保存失败。") }
    return base.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(leaf)
  }

  private func sameFile(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
    a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
    a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
  }

  private func copyRegularFile(_ source: Int32, before: stat, target: Int32) throws -> Data {
    var buffer = [UInt8](repeating: 0, count: 256 * 1024)
    var hash = SHA256(), copied: Int64 = 0
    while true {
      let n = buffer.withUnsafeMutableBytes { Darwin.read(source, $0.baseAddress, $0.count) }
      if n < 0 && errno == EINTR { continue }
      guard n >= 0, copied + Int64(n) <= before.st_size else { throw Self.error("读取文件失败或原文件已变化。") }
      if n == 0 { break }
      try buffer.withUnsafeBytes {
        let bytes = UnsafeRawBufferPointer(rebasing: $0.prefix(n))
        hash.update(bufferPointer: bytes)
        try writeAll(target, bytes)
      }
      copied += Int64(n)
    }
    var after = stat(), output = stat()
    guard Darwin.fstat(source, &after) == 0, sameFile(before, after), copied == before.st_size,
          Darwin.fstat(target, &output) == 0, output.st_size == copied else {
      throw Self.error("原文件已变化或复制不完整，请重试。")
    }
    return Data(hash.finalize())
  }

  private struct ImportBatch {
    var identities = Set<String>()
    var digests = [String: Set<Data>]()
  }

  private func importWorkspaceFile(url: URL, dir: Int32, batch: inout ImportBatch) throws -> String? {
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw Self.error("文件无法读取，可能已移动或删除。") }
    defer { Darwin.close(fd) }
    var before = stat()
    guard Darwin.fstat(fd, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG else {
      throw Self.error("仅支持导入普通文件。")
    }
    let identity = "\(before.st_dev):\(before.st_ino)"
    if batch.identities.contains(identity) { return nil }
    let name = safeLeaf(url.lastPathComponent)
    var digest = Data()
    let saved = try publishFile(in: dir, name: name) { target in
      digest = try copyRegularFile(fd, before: before, target: target)
      var current = stat()
      guard Darwin.lstat(url.path, &current) == 0, sameFile(before, current) else {
        throw Self.error("导入时原文件已被替换，请重试。")
      }
      return batch.digests[name]?.contains(digest) != true
    }
    if saved != nil {
      batch.identities.insert(identity)
      batch.digests[name, default: []].insert(digest)
    }
    return saved
  }

  private func importWorkspaceFiles(urls: [URL]) throws -> [String: Any] {
    let dir = try scopedFolder(supportDirectory(), ["workspaces", "default", "imports"], create: true)
    defer { Darwin.close(dir) }
    var batch = ImportBatch(), saved = [String](), failures = [[String: String]]()
    var duplicates = 0, noSpace: String?
    // Serial within a batch: one source and one temporary file at a time.
    for url in urls {
      do {
        if let noSpace {
          failures.append(["name": url.lastPathComponent, "reason": noSpace])
        } else if let leaf = try importWorkspaceFile(url: url, dir: dir, batch: &batch) {
          saved.append(leaf)
        } else {
          duplicates += 1
        }
      } catch {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && [Int(ENOSPC), Int(EDQUOT)].contains(ns.code) {
          noSpace = ns.localizedDescription
        }
        failures.append(["name": url.lastPathComponent, "reason": ns.localizedDescription])
      }
    }
    return ["count": saved.count, "names": saved, "folder": "imports",
            "failedCount": failures.count, "failures": failures, "duplicateCount": duplicates]
  }

  private func exportMacDiagnostics() throws -> Any? {
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
    let name = "moze-mac-diagnostics-\(stamp).json"
    let health = (try? request("GET", "/api/health")) ?? [:]
    let payload: [String: Any] = [
      "generatedAt": ISO8601DateFormatter().string(from: Date()),
      "bundleId": Bundle.main.bundleIdentifier ?? "app.moze.macos",
      "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "0.1.198",
      "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "1",
      "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
      "serverPort": Int(localPort),
      "companionPort": Int(companionPort),
      "desktop": hostDesktopState(),
      "health": health,
    ]
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    let file = try saveUnique(data, name: name, base: supportDirectory(), folder: "exports")
    DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    return NSNull()
  }

  private func aboutInfo() throws -> [String: Any] {
    let info = Bundle.main.infoDictionary ?? [:]
    let health = try? request("GET", "/api/health")
    let osVer = ProcessInfo.processInfo.operatingSystemVersion
    return [
      "appVersion": info["CFBundleShortVersionString"] as? String ?? "0.1.198",
      "versionCode": Int(info["CFBundleVersion"] as? String ?? "1") ?? 1,
      "packageName": Bundle.main.bundleIdentifier ?? "app.moze.macos",
      "android": ProcessInfo.processInfo.operatingSystemVersionString,
      "sdk": "macOS \(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)",
      "manufacturer": "Apple",
      "model": Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
      "workspace": "Moze Mac",
      "address": "http://127.0.0.1:\(localPort)",
      "serverVersion": health?["version"] ?? NSNull(),
      "harnessPhase": "READY",
      "harnessPort": Int(localPort),
      "docsUrl": "https://www.openmausbot.com",
      "sourceUrl": "https://github.com/milind-soni/OpenMausBot",
    ]
  }

  private func aiSettings(refresh: Bool) throws -> [String: Any] {
    let instancesPayload = try? request("GET", refresh ? "/api/instances?fresh=1" : "/api/instances")
    let configReply = try? request("GET", "/api/config")
    let config = configReply ?? [:]
    let rawInstances = instancesPayload?["instances"] as? [[String: Any]]
    let engines: [[String: Any]] = (rawInstances ?? []).map { entry in
      let instanceId = entry["instanceId"] as? String ?? entry["id"] as? String ?? ""
      let snapshot = entry["snapshot"] as? [String: Any] ?? [:]
      let state = snapshot["state"] as? String ?? "unknown"
      let auth = entry["authentication"] as? [String: Any]
      let models = entry["models"] as? [String: Any] ?? [:]
      let options = (models["options"] as? [[String: Any]] ?? []).compactMap { option -> [String: Any]? in
        guard let id = option["id"] as? String, !id.isEmpty else { return nil }
        let variants = (option["variants"] as? [[String: Any]] ?? []).compactMap { variant -> [String: Any]? in
          guard let vId = variant["id"] as? String, !vId.isEmpty else { return nil }
          return ["id": vId, "label": (variant["label"] as? String)?.isEmpty == false ? variant["label"]! : vId]
        }
        var row: [String: Any] = ["id": id, "label": (option["label"] as? String)?.isEmpty == false ? option["label"]! : id, "variants": variants]
        if let window = option["contextWindow"] as? Int, window > 0 { row["contextWindow"] = window }
        if let levels = option["effortLevels"] as? [String] { row["effortLevels"] = levels }
        return row
      }
      let caps = entry["capabilities"] as? [String: Any] ?? [:]
      let keyEntry = keyEntryFor(instanceId)
      let keyConfigured = keyEntry.flatMap { (config[$0.section] as? [String: Any])?["configured"] as? Bool }
      return [
        "instanceId": instanceId,
        "name": entry["displayName"] ?? entry["label"] ?? entry["driverKind"] ?? instanceId,
        "driverKind": entry["driverKind"] ?? "",
        "ready": state == "available" || state == "ready",
        "authenticated": ((snapshot["authenticated"] as? Bool) ?? (auth?["authenticated"] as? Bool)) as Any? ?? NSNull(),
        "isCli": entry["cliDefault"] is String || entry["cli"] is String,
        "hasAuth": auth?["method"] != nil,
        "canSignOut": auth?["signOut"] as? Bool == true,
        "keyLabel": keyEntry?.label ?? NSNull(),
        "keyConfigured": keyConfigured ?? NSNull(),
        "effortLevels": caps["effortLevels"] ?? [],
        "options": options,
      ]
    }
    // GET /api/config omits these persisted values. Only the ready, embedded
    // child's own app data is eligible; never inspect a peer's config or
    // return an unfiltered object from disk.
    typealias PreferenceReadback = (model: [String: String]?, frequency: String?)
    func projectPreferences(_ raw: [String: Any]) -> PreferenceReadback {
      let ui = raw["ui"] as? [String: Any]
      let frequency = (ui?["iuiFrequency"] as? String).flatMap {
        ["always", "often", "auto", "off"].contains($0) ? $0 : nil
      }
      func identifier(_ raw: Any?) -> String? {
        guard let id = raw as? String, id.utf8.count <= 160,
              id.range(of: #"^[A-Za-z0-9][A-Za-z0-9._+:/-]*\z"#, options: .regularExpression) != nil,
              !id.contains(".."), !id.contains("://"),
              id.range(of: #"(?i)(?:^|[^a-z0-9])(?:sk[-_]|rk[-_]|gh[pousr]_|github_pat_|glpat-|hf_|npm_|xox[baprs]-|ya29\.|AKIA|ASIA[A-Z0-9]{16}|AIza|bearer|secret|password|api[_-]?key|token)|eyJ[A-Za-z0-9_-]+\.|[a-zA-Z0-9]{36,}"#, options: .regularExpression) == nil
        else { return nil }
        return id
      }
      guard let model = raw["defaultModelSelection"] as? [String: Any],
            let owner = identifier(model["instanceId"]), let id = identifier(model["model"]),
            model["variant"] == nil || model["effort"] == nil else { return (nil, frequency) }
      var safe = ["instanceId": owner, "model": id]
      for field in ["effort", "variant"] where model[field] != nil {
        guard let value = identifier(model[field]), value.utf8.count <= 64 else { return (nil, frequency) }
        safe[field] = value
      }
      return (safe, frequency)
    }

    func storedPreferences() -> PreferenceReadback {
      let unavailable: PreferenceReadback = (nil, nil)
      // handle() called ready() before entering this branch. Pin the
      // child and check its launch directory for the entire bounded read.
      serverLock.lock(); defer { serverLock.unlock() }
      guard configReply != nil, !serverStarting, let child = server, child.isRunning,
            let root = try? supportDirectory(),
            let configured = child.environment?["OMB_DATA_DIR"] else { return unavailable }
      let directory = root.appendingPathComponent("workspace-phone", isDirectory: true)
      guard directory.path == configured else { return unavailable }
      let dirFD = Darwin.open(directory.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
      guard dirFD >= 0 else { return unavailable }
      defer { Darwin.close(dirFD) }
      var parent = stat()
      guard fstat(dirFD, &parent) == 0, parent.st_uid == geteuid(),
            (parent.st_mode & 0o022) == 0 else { return unavailable }
      let fd = Darwin.openat(dirFD, "config.json", O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
      guard fd >= 0 else { return unavailable }
      defer { Darwin.close(fd) }
      var file = stat()
      guard fstat(fd, &file) == 0, (file.st_mode & S_IFMT) == S_IFREG,
            file.st_uid == geteuid(), file.st_nlink == 1, (file.st_mode & 0o022) == 0,
            file.st_size > 0, file.st_size <= 256 * 1024 else { return unavailable }
      var bytes = Data(count: Int(file.st_size) + 1)
      let count = bytes.withUnsafeMutableBytes { buffer -> Int in
        Darwin.read(fd, buffer.baseAddress!, buffer.count)
      }
      var current = stat()
      guard count == Int(file.st_size), child.isRunning,
            fstatat(dirFD, "config.json", &current, AT_SYMLINK_NOFOLLOW) == 0,
            current.st_ino == file.st_ino, current.st_dev == file.st_dev,
            current.st_size == file.st_size, current.st_nlink == 1,
            current.st_mtimespec.tv_sec == file.st_mtimespec.tv_sec,
            current.st_mtimespec.tv_nsec == file.st_mtimespec.tv_nsec,
            let value = try? JSONSerialization.jsonObject(with: bytes.prefix(count)) as? [String: Any]
      else { return unavailable }
      return projectPreferences(value)
    }

    let reply = projectPreferences(config)
    let frequencyOmitted = config["ui"] == nil ||
      (config["ui"] as? [String: Any]).map { $0["iuiFrequency"] == nil } == true
    let stored: PreferenceReadback = config["defaultModelSelection"] == nil || frequencyOmitted
      ? storedPreferences() : (nil, nil)
    let def = config["defaultModelSelection"] == nil ? stored.model : reply.model
    let frequency = frequencyOmitted ? stored.frequency : reply.frequency
    return [
      "engines": engines,
      "enginesError": rawInstances == nil ? "The server did not answer /api/instances" : NSNull(),
      "defaultInstanceId": def?["instanceId"] as Any? ?? NSNull(),
      "defaultModel": def?["model"] as Any? ?? NSNull(),
      "defaultVariant": def?["variant"] as Any? ?? NSNull(),
      "defaultEffort": def?["effort"] as Any? ?? NSNull(),
      "iuiFrequency": frequency as Any? ?? NSNull(),
    ]
  }

  private func saveProviderConfigKey(instanceId: String, value: String) throws -> Any? {
    guard let entry = keyEntryFor(instanceId) else { throw Self.error("不支持的服务商实例") }
    let field: String
    switch entry.credentialName {
    case "opencodeGoApiKey": field = "apiKey"
    case "composioApiKey": field = "apiKey"
    default: field = "key"
    }
    _ = try request("PUT", "/api/config", body: [entry.section: [field: value]])
    _ = try? request("GET", "/api/instances?fresh=1")
    return NSNull()
  }

  private func providerKeyPool(_ args: [String: Any]) throws -> [String: Any] {
    let section = sectionFor(args)
    guard !section.isEmpty else { return ["section": "", "provider": NSNull()] }
    let vault = (try? request("GET", "/api/keys")) ?? [:]
    let providers = vault["providers"] as? [String: Any] ?? [:]
    return ["section": section, "provider": providers[section] ?? NSNull()]
  }

  private func addProviderKey(_ args: [String: Any]) throws -> [String: Any] {
    let section = sectionFor(args)
    let keyVal = (args["key"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !section.isEmpty, !keyVal.isEmpty else { throw Self.error("密钥不能为空") }
    let label = (args["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    var body: [String: Any] = ["label": label.isEmpty ? "Key" : label, "key": keyVal, "activate": args["activate"] as? Bool ?? true]
    if let baseUrl = (args["baseUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !baseUrl.isEmpty {
      body["baseUrl"] = baseUrl
    }
    let res = try request("POST", "/api/keys/\(safe(section))", body: body)
    _ = try? request("GET", "/api/instances?fresh=1")
    return res
  }

  private func updateProviderKey(_ args: [String: Any]) throws -> [String: Any] {
    let section = sectionFor(args)
    let keyId = try key(args["id"])
    var patch: [String: Any] = [:]
    if let label = args["label"] as? String { patch["label"] = label }
    if let enabled = args["enabled"] as? Bool { patch["enabled"] = enabled }
    if let activate = args["activate"] as? Bool { patch["activate"] = activate }
    let res = try request("PATCH", "/api/keys/\(safe(section))/\(keyId)", body: patch)
    _ = try? request("GET", "/api/instances?fresh=1")
    return res
  }

  private func deleteProviderKey(_ args: [String: Any]) throws -> [String: Any] {
    let section = sectionFor(args)
    let keyId = try key(args["id"])
    let res = try request("DELETE", "/api/keys/\(safe(section))/\(keyId)")
    _ = try? request("GET", "/api/instances?fresh=1")
    return res
  }

  private func testProviderKey(_ args: [String: Any]) throws -> [String: Any] {
    let section = sectionFor(args)
    let keyId = try key(args["id"])
    return try request("POST", "/api/keys/\(safe(section))/\(keyId)/test", body: [:])
  }

  private func setProviderKeyStrategy(_ args: [String: Any]) throws -> [String: Any] {
    let section = sectionFor(args)
    let strategy = args["strategy"] as? String ?? ""
    guard !section.isEmpty, !strategy.isEmpty else { throw Self.error("策略参数无效") }
    return try request("PATCH", "/api/keys/\(safe(section))/strategy", body: ["strategy": strategy])
  }

  private func saveDefaultModel(_ args: [String: Any]) throws -> Any? {
    var selection: [String: Any] = [
      "instanceId": args["instanceId"] as? String ?? "",
      "model": args["model"] as? String ?? "",
    ]
    if let variant = args["variant"] as? String, !variant.isEmpty { selection["variant"] = variant }
    else if let effort = args["effort"] as? String, !effort.isEmpty { selection["effort"] = effort }
    _ = try request("PUT", "/api/config", body: ["defaultModelSelection": selection])
    return NSNull()
  }

  private func vaultSettings() throws -> [String: Any] {
    let root = try request("GET", "/api/vault")
    var secrets: [[String: Any]] = []
    var linkedCount = 0
    for row in (root["secrets"] as? [[String: Any]] ?? []) {
      if (row["source"] as? String) == "linked" {
        linkedCount += 1
        continue
      }
      let botsVal = row["bots"]
      let botsLabel: String
      if let list = botsVal as? [String] { botsLabel = list.joined(separator: ", ") }
      else if let str = botsVal as? String { botsLabel = str }
      else { botsLabel = "all" }
      secrets.append([
        "id": row["id"] ?? "",
        "name": (row["name"] as? String)?.isEmpty == false ? row["name"]! : (row["id"] ?? ""),
        "bots": botsLabel,
        "source": row["source"] ?? "settings",
        "createdAt": row["createdAt"] ?? 0,
        "updatedAt": row["updatedAt"] ?? 0,
        "lastUsedAt": row["lastUsedAt"] ?? NSNull(),
        "refOnly": row["refOnly"] as? Bool ?? false,
      ])
    }
    return [
      "secrets": secrets,
      "linkedCount": linkedCount,
      "loginsCount": (root["logins"] as? [Any])?.count ?? 0,
      "onePasswordConnected": ((root["onePassword"] as? [String: Any])?["connected"] as? Bool) ?? false,
      "bitwardenConnected": ((root["bitwarden"] as? [String: Any])?["connected"] as? Bool) ?? false,
      "error": NSNull(),
    ]
  }

  private func featuresSnapshot() throws -> [String: Any] {
    let config = try request("GET", "/api/config")
    var rows: [[String: Any]] = []
    for topKey in ["freehand", "superBrain"] {
      let section = config[topKey] as? [String: Any]
      rows.append([
        "key": topKey,
        "title": topKey,
        "subtitle": NSNull(),
        "enabled": (section?["enabled"] as? Bool) == true,
      ])
    }
    if let features = config["features"] as? [String: Any] {
      for k in features.keys.sorted() where k != "freehand" && k != "superBrain" {
        if let boolVal = features[k] as? Bool {
          rows.append([
            "key": k,
            "title": k,
            "subtitle": NSNull(),
            "enabled": boolVal,
          ])
        }
      }
    }
    let brain = config["superBrain"] as? [String: Any]
    return [
      "features": rows,
      "superBrain": [
        "enabled": (brain?["enabled"] as? Bool) == true,
        "triggerMode": (brain?["triggerMode"] as? String)?.isEmpty == false ? brain!["triggerMode"]! : "on_stuck",
        "openingReply": (brain?["openingReply"] as? Bool) == true,
      ],
    ]
  }

  private func saveFeature(_ args: [String: Any]) throws -> [String: Any] {
    guard let keyName = args["key"] as? String, !keyName.isEmpty else {
      return ["ok": false, "error": "missing key"]
    }
    let enabled = args["enabled"] as? Bool ?? false
    let patch: [String: Any] = (keyName == "freehand" || keyName == "superBrain")
      ? [keyName: ["enabled": enabled]]
      : ["features": [keyName: enabled]]
    _ = try request("PUT", "/api/config", body: patch)
    return ["ok": true]
  }

  private func saveSuperBrainSettings(_ args: [String: Any]) throws -> [String: Any] {
    var patch: [String: Any] = [:]
    if let enabled = args["enabled"] as? Bool { patch["enabled"] = enabled }
    if let mode = args["triggerMode"] as? String, !mode.isEmpty { patch["triggerMode"] = mode }
    if let opening = args["openingReply"] as? Bool { patch["openingReply"] = opening }
    guard !patch.isEmpty else { return ["ok": false, "error": "nothing to save"] }
    _ = try request("PUT", "/api/config", body: ["superBrain": patch])
    return ["ok": true]
  }

  private func advancedSettings() throws -> [String: Any] {
    let advanced = UserDefaults.standard.bool(forKey: "moze.advanced")
    let workspace = try? dataWorkspaceRoot().path
    let health = try? request("GET", "/api/health")
    let config = try? request("GET", "/api/config")
    let ce = config?["contextEngine"] as? [String: Any]
    return [
      "advanced": advanced,
      "workspace": workspace ?? NSNull(),
      "version": health?["version"] ?? NSNull(),
      "pid": health?["pid"] ?? -1,
      "port": Int(localPort),
      "contextEngine": [
        "promptMode": (ce?["promptMode"] as? String)?.isEmpty == false ? ce!["promptMode"]! : "balanced",
        "intentToolGating": ce?["intentToolGating"] as? Bool ?? true,
      ],
    ]
  }

  private func saveContextEngine(_ args: [String: Any]) throws -> [String: Any] {
    var patch: [String: Any] = [:]
    if let mode = args["promptMode"] as? String, !mode.isEmpty { patch["promptMode"] = mode }
    if let gating = args["intentToolGating"] as? Bool { patch["intentToolGating"] = gating }
    guard !patch.isEmpty else { return ["ok": false, "error": "nothing to save"] }
    _ = try request("PUT", "/api/config", body: ["contextEngine": patch])
    return ["ok": true]
  }

  private func dayRange(_ days: Int) -> (from: String, to: String) {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let now = Date()
    let fromDate = Calendar.current.date(byAdding: .day, value: -(max(days - 1, 0)), to: now) ?? now
    return (formatter.string(from: fromDate), formatter.string(from: now))
  }

  private func formatTraceRoot(_ row: [String: Any]) -> [String: Any] {
    let bots = (row["bots"] as? [[String: Any]] ?? []).compactMap { bot -> String? in
      let name = (bot["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      return (name?.isEmpty == false ? name : (bot["id"] as? String))
    }
    return [
      "id": row["id"] ?? "",
      "title": row["title"] ?? "",
      "source": row["source"] ?? "",
      "startedAt": row["startedAt"] ?? 0,
      "endedAt": row["endedAt"] ?? NSNull(),
      "durationMs": row["durationMs"] ?? 0,
      "timed": row["timed"] as? Bool ?? false,
      "running": row["running"] as? Bool ?? false,
      "botNames": bots,
      "tokens": row["tokens"] ?? 0,
      "input": row["input"] ?? 0,
      "output": row["output"] ?? 0,
      "errors": row["errors"] ?? 0,
      "costUsd": row["costUsd"] ?? NSNull(),
      "usageStatus": row["usageStatus"] ?? "",
    ]
  }

  private func usageTraces(_ args: [String: Any]) throws -> [String: Any] {
    let days = (args["days"] as? NSNumber)?.intValue ?? 30
    let range = days <= 7 ? 7 : 30
    let window = dayRange(range)
    if let offset = (args["offset"] as? NSNumber)?.intValue {
      let chunk = try request("GET", "/api/usage/traces?from=\(window.from)&to=\(window.to)&offset=\(offset)&limit=50")
      let roots = (chunk["roots"] as? [[String: Any]] ?? []).map(formatTraceRoot)
      return ["roots": roots, "next": chunk["next"] ?? NSNull(), "days": range]
    }
    let page = try request("GET", "/api/usage/traces?from=\(window.from)&to=\(window.to)&limit=50")
    let tz = TimeZone.current.identifier.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "UTC"
    let insights = try? request("GET", "/api/usage/insights?from=\(window.from)&to=\(window.to)&tz=\(tz)")
    let roots = (page["roots"] as? [[String: Any]] ?? []).map(formatTraceRoot)
    let totals = page["totals"] as? [String: Any] ?? [:]
    let insTotals = insights?["totals"] as? [String: Any]
    return [
      "fromDay": String((page["from"] as? String ?? window.from).prefix(10)),
      "toDay": String((page["to"] as? String ?? window.to).prefix(10)),
      "next": page["next"] ?? NSNull(),
      "roots": roots,
      "totals": [
        "tokens": totals["tokens"] ?? 0,
        "input": totals["input"] ?? 0,
        "output": totals["output"] ?? 0,
        "durationMs": totals["durationMs"] ?? 0,
        "steps": totals["steps"] ?? 0,
        "errors": totals["errors"] ?? 0,
        "costUsd": totals["costUsd"] ?? NSNull(),
      ],
      "insights": insTotals.map { data in
        [
          "turns": data["turns"] ?? 0,
          "activeDays": data["activeDays"] ?? 0,
          "days": data["days"] ?? 0,
          "errors": data["errors"] ?? 0,
          "input": data["input"] ?? 0,
          "output": data["output"] ?? 0,
          "durationMs": data["durationMs"] ?? 0,
          "costUsd": data["costUsd"] ?? NSNull(),
        ]
      } ?? NSNull(),
      "error": NSNull(),
      "days": range,
    ]
  }

  private func usageTraceDetail(_ args: [String: Any]) throws -> [String: Any] {
    let id = args["id"] as? String ?? ""
    guard !id.isEmpty else { throw Self.error("缺少运行编号") }
    let at = (args["at"] as? NSNumber)?.int64Value ?? 0
    let path = "/api/usage/traces/\(safe(id))" + (at > 0 ? "?at=\(at)" : "")
    let detail = try request("GET", path)
    guard let root = detail["root"] as? [String: Any] else { throw Self.error("未找到运行详情") }
    let turns = (detail["turns"] as? [[String: Any]] ?? []).map { row -> [String: Any] in
      let tokens = row["tokens"] as? [String: Any] ?? [:]
      let started = (row["startedAt"] as? NSNumber)?.int64Value ?? 0
      let ended = (row["endedAt"] as? NSNumber)?.int64Value
      let duration = ended.map { max($0 - started, 0) } ?? 0
      let steps = (row["children"] as? [[String: Any]] ?? []).map { child -> [String: Any] in
        let childTokens = child["tokens"] as? [String: Any] ?? [:]
        let total = ((childTokens["input"] as? NSNumber)?.int64Value ?? 0) + ((childTokens["output"] as? NSNumber)?.int64Value ?? 0)
        return [
          "id": child["id"] ?? "",
          "startedAt": child["startedAt"] ?? 0,
          "endedAt": child["endedAt"] ?? NSNull(),
          "tokenTotal": total,
          "contextTokens": child["contextTokens"] ?? 0,
        ]
      }
      return [
        "id": row["id"] ?? "",
        "botName": row["botName"] ?? "",
        "model": row["model"] ?? "",
        "driverKind": row["driverKind"] ?? "",
        "status": row["status"] ?? "",
        "startedAt": started,
        "durationMs": duration,
        "input": tokens["input"] ?? 0,
        "output": tokens["output"] ?? 0,
        "cachedInput": tokens["cachedInput"] ?? 0,
        "contextTokens": row["contextTokens"] ?? 0,
        "costUsd": row["costUsd"] ?? NSNull(),
        "steps": steps,
      ]
    }
    return ["root": formatTraceRoot(root), "turns": turns]
  }

  private func exportUsageCsv() throws -> [String: Any] {
    let window = dayRange(30)
    let authToken = try token()
    var components = URLComponents(url: baseURL.appendingPathComponent("api/usage.csv"), resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: "from", value: window.from), URLQueryItem(name: "to", value: window.to)]
    var req = URLRequest(url: components.url!, timeoutInterval: 30)
    req.httpMethod = "GET"
    req.setValue("Bearer \(authToken)", forHTTPHeaderField: "authorization")
    let sem = DispatchSemaphore(value: 0); var data = Data(); var response: URLResponse?; var failure: Error?
    requestSession.dataTask(with: req) { body, res, err in data = body ?? Data(); response = res; failure = err; sem.signal() }.resume(); sem.wait()
    if let failure { throw failure }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw Self.error("导出 CSV 失败 (HTTP \(status))") }
    let name = "usage-\(window.from)-\(window.to).csv"
    let file = try saveUnique(data, name: name, base: supportDirectory(), folder: "exports")
    DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    return ["name": file.lastPathComponent, "shared": true]
  }

  private func saveUsageBudget(_ args: [String: Any]) throws -> Bool {
    guard let amountNum = args["monthlyUsd"] as? NSNumber else { throw Self.error("请输入每月预算金额") }
    let clamped = min(max(amountNum.doubleValue, 0.0), 1_000_000.0)
    var budgets: [String: Any] = ["monthlyUsd": clamped]
    if let warn = (args["warnAtPercent"] as? NSNumber)?.intValue {
      budgets["warnAtPercent"] = min(max(warn, 1), 100)
    }
    _ = try request("PUT", "/api/config", body: ["budgets": budgets])
    return true
  }

  private func usageSurfaceSnapshot(range: String?) throws -> [String: Any] {
    let normalized = (range ?? "week").lowercased()
    let days: Int
    switch normalized {
    case "day": days = 1
    case "month": days = 30
    default: days = 7
    }
    let window = dayRange(days)
    let root = try request("GET", "/api/usage?from=\(window.from)&to=\(window.to)&groupBy=bot")
    let total = root["total"] as? [String: Any] ?? [:]
    let input = (total["input"] as? NSNumber)?.int64Value ?? 0
    let output = (total["output"] as? NSNumber)?.int64Value ?? 0
    let groups = (root["groups"] as? [[String: Any]] ?? []).map { group -> [String: Any] in
      [
        "key": group["key"] ?? "",
        "label": (group["label"] as? String)?.isEmpty == false ? group["label"]! : "Bot",
        "turns": group["turns"] ?? 0,
        "input": group["input"] ?? 0,
        "output": group["output"] ?? 0,
        "cachedInput": group["cachedInput"] ?? 0,
        "costUsd": group["costUsd"] ?? NSNull(),
        "estimatedUsd": group["estimatedUsd"] ?? NSNull(),
        "unpriced": group["unpriced"] ?? 0,
        "barTokens": group["barTokens"] ?? 0,
      ]
    }
    return [
      "loading": false,
      "error": NSNull(),
      "range": normalized,
      "turns": total["turns"] ?? 0,
      "input": input,
      "output": output,
      "cachedInput": total["cachedInput"] ?? 0,
      "totalTokens": input + output,
      "costUsd": total["costUsd"] ?? NSNull(),
      "estimatedUsd": total["estimatedUsd"] ?? NSNull(),
      "unpriced": total["unpriced"] ?? 0,
      "currency": ((root["billing"] as? [String: Any])?["currency"] as? String) ?? "USD",
      "budget": root["budget"] ?? NSNull(),
      "groups": groups,
    ]
  }

  private func roomsSnapshot() throws -> [String: Any] {
    let fleet = try request("GET", "/api/bots?messages=0")
    var botNames: [String: String] = [:]
    for bot in (fleet["bots"] as? [[String: Any]] ?? []) {
      if let id = bot["id"] as? String, !id.isEmpty {
        botNames[id] = (bot["name"] as? String)?.isEmpty == false ? bot["name"] as! String : id
      }
    }
    let rooms = (fleet["groups"] as? [[String: Any]] ?? []).map { group -> [String: Any] in
      let memberIds = group["memberIds"] as? [String] ?? []
      let tasks = (group["tasks"] as? [[String: Any]] ?? []).map { t -> [String: Any] in
        [
          "threadId": t["threadId"] ?? "",
          "title": t["title"] ?? "",
          "unread": t["unread"] ?? false,
          "working": t["busy"] ?? false,
          "updatedAt": t["updatedAt"] ?? 0,
        ]
      }
      return [
        "id": group["id"] ?? "",
        "name": group["name"] ?? "",
        "description": group["description"] ?? "",
        "memberIds": memberIds,
        "memberNames": memberIds.map { botNames[$0] ?? $0 },
        "threadId": group["threadId"] ?? (tasks.first?["threadId"] ?? ""),
        "threadCount": tasks.count,
        "unread": group["unread"] ?? 0,
        "working": group["busy"] ?? false,
        "lastActivity": (tasks.first?["updatedAt"]) ?? 0,
        "threads": tasks,
      ]
    }
    return ["loading": false, "error": NSNull(), "rooms": rooms]
  }

  private func updateRoom(_ args: [String: Any]) throws -> [String: Any] {
    let roomId = try key(args["roomId"])
    let fields = args["fields"] as? [String: Any] ?? [:]
    let res = try request("PATCH", "/api/groups/\(roomId)", body: fields)
    let fleet = try? request("GET", "/api/bots?messages=0")
    var botNames: [String: String] = [:]
    for bot in (fleet?["bots"] as? [[String: Any]] ?? []) {
      if let id = bot["id"] as? String, !id.isEmpty {
        botNames[id] = (bot["name"] as? String)?.isEmpty == false ? bot["name"] as! String : id
      }
    }
    let group = (fleet?["groups"] as? [[String: Any]] ?? []).first { ($0["id"] as? String) == roomId }
      ?? (res["group"] as? [String: Any])
    if let group {
      let memberIds = group["memberIds"] as? [String] ?? []
      return [
        "id": group["id"] ?? roomId,
        "name": group["name"] ?? "",
        "description": group["description"] ?? "",
        "memberIds": memberIds,
        "memberNames": memberIds.map { botNames[$0] ?? $0 },
      ]
    }
    let memberIds = fields["memberIds"] as? [String] ?? []
    return [
      "id": roomId,
      "name": fields["name"] as? String ?? "",
      "description": fields["description"] as? String ?? "",
      "memberIds": memberIds,
      "memberNames": memberIds,
    ]
  }

  private func filesSnapshot() throws -> [String: Any] {
    var out: [[String: Any]] = [], trashed: [[String: Any]] = []
    let fm = FileManager.default
    func scan(dir: URL, origin: String, originKind: String, depth: Int, botId: String = "", threadId: String = "") {
      guard depth >= 0, out.count < 2500,
            (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
            let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles]) else {
        return
      }
      if originKind == "workspace" { trashed.append(contentsOf: trashedFiles(in: dir)) }
      for child in children {
        if out.count >= 2500 { return }
        var info = stat()
        guard Darwin.lstat(child.path, &info) == 0, (info.st_mode & S_IFMT) != S_IFLNK else { continue }
        let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        if values?.isDirectory == true {
          if depth > 0 { scan(dir: child, origin: origin, originKind: originKind, depth: depth - 1, botId: botId, threadId: threadId) }
          continue
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else { continue }
        let size = info.st_size
        let ext = child.pathExtension.lowercased()
        let utType = UTType(filenameExtension: ext)
        let mime = utType?.preferredMIMEType ?? "application/octet-stream"
        let isImage = utType?.conforms(to: .image) == true
        let isText = utType?.conforms(to: .text) == true || ["md", "txt", "json", "csv", "log", "yaml", "yml", "xml", "html", "js", "ts", "dart", "swift", "kt", "py", "sh"].contains(ext)
        let modified = Int64(info.st_mtimespec.tv_sec) * 1000 + Int64(info.st_mtimespec.tv_nsec / 1_000_000)
        out.append([
          "name": child.lastPathComponent,
          "path": child.standardizedFileURL.path,
          "origin": origin,
          "originKind": originKind, "botId": botId, "threadId": threadId,
          "size": size,
          "modified": modified,
          "mime": mime,
          "isImage": isImage,
          "isText": isText,
        ])
      }
    }
    let userRoot = try userWorkspaceRoot()
    scan(dir: userRoot, origin: "Moze Mac", originKind: "workspace", depth: 2)
    let dataRoot = try dataWorkspaceRoot()
    let fleet = try? request("GET", "/api/bots?messages=0")
    var botNames: [String: String] = [:]
    for bot in (fleet?["bots"] as? [[String: Any]] ?? []) {
      if let id = bot["id"] as? String { botNames[id] = (bot["name"] as? String) ?? id }
    }
    let botsRoot = dataRoot.appendingPathComponent("workspaces", isDirectory: true)
    if let botDirs = try? fm.contentsOfDirectory(at: botsRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
      for dir in botDirs where ((try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true) {
        let name = botNames[dir.lastPathComponent] ?? dir.lastPathComponent
        scan(dir: dir, origin: "\(name) workspace", originKind: "bot", depth: 2, botId: dir.lastPathComponent)
      }
    }
    let tasksRoot = dataRoot.appendingPathComponent("task-workspaces", isDirectory: true)
    if let botDirs = try? fm.contentsOfDirectory(at: tasksRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
      for botDir in botDirs where ((try? botDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true) {
        let name = botNames[botDir.lastPathComponent] ?? botDir.lastPathComponent
        if let threadDirs = try? fm.contentsOfDirectory(at: botDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
          for tDir in threadDirs where ((try? tDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true) {
            scan(dir: tDir, origin: "\(name) · Thread", originKind: "thread", depth: 2, botId: botDir.lastPathComponent, threadId: tDir.lastPathComponent)
          }
        }
      }
    }
    out.sort { (($0["modified"] as? Int64) ?? 0) > (($1["modified"] as? Int64) ?? 0) }
    return ["loading": false, "error": NSNull(), "files": out,
            "workspaceRoot": userRoot.path, "workspaceId": "default",
            "fileOps": ["copy", "move", "trash", "restore"], "trashedFiles": trashed,
            "truncated": out.count >= 2500]
  }

  // MARK: - Scoped workspace mutations
  private func workspaceParts(_ path: String, under root: URL, allowRoot: Bool = false,
                              restoring: Bool = false) throws -> [String] {
    if allowRoot && path == root.path { return [] }
    guard path.hasPrefix(root.path + "/") else { throw Self.error("文件不在当前工作区。") }
    let parts = path.dropFirst(root.path.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && !$0.contains("\0") && $0 != "." && $0 != ".." }) else {
      throw Self.error("文件路径无效。")
    }
    if restoring {
      guard parts.count >= 3, parts[parts.count - 3] == ".moze-trash",
            UUID(uuidString: parts[parts.count - 2]) != nil,
            !parts.dropLast(3).contains(where: { $0.hasPrefix(".") }),
            !parts.last!.hasPrefix(".") else { throw Self.error("回收站记录无效。") }
    } else if parts.contains(where: { $0.hasPrefix(".") }) {
      throw Self.error("不能在这里更改隐藏文件。")
    }
    return parts
  }

  private func mutationFile(_ parent: Int32, name: String, args: [String: Any]) throws -> stat {
    var info = stat()
    guard Darwin.fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
          (info.st_mode & S_IFMT) == S_IFREG else {
      throw Self.error("文件已移动或不可用，请刷新列表。")
    }
    if let size = args["expectedSize"] as? NSNumber, size.int64Value != info.st_size {
      throw Self.error("文件大小已变化，请刷新列表。")
    }
    let mtime = Int64(info.st_mtimespec.tv_sec) * 1000 + Int64(info.st_mtimespec.tv_nsec / 1_000_000)
    if let expected = args["expectedModified"] as? NSNumber, expected.int64Value != mtime {
      throw Self.error("文件已修改，请刷新列表。")
    }
    return info
  }

  // Each item lives in its original parent's .moze-trash/<uuid>/<name>.
  // Restoring needs no mutable path metadata or second file write. A crash
  // on either side of rename leaves exactly one complete, discoverable file.
  private func trashedFiles(in dir: URL) -> [[String: Any]] {
    let trash = dir.appendingPathComponent(".moze-trash", isDirectory: true)
    let fm = FileManager.default
    guard let props = try? trash.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
          props.isDirectory == true, props.isSymbolicLink != true,
          let bins = try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) else { return [] }
    var rows = [[String: Any]]()
    for bin in bins where UUID(uuidString: bin.lastPathComponent) != nil {
      guard let meta = try? bin.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            meta.isDirectory == true, meta.isSymbolicLink != true,
            let files = try? fm.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
      for file in files {
        var info = stat()
        guard Darwin.lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
        // Preserve the caller's root spelling (e.g. /var vs /private/var).
        let item = trash.appendingPathComponent(bin.lastPathComponent).appendingPathComponent(file.lastPathComponent)
        rows.append(["path": item.path, "name": file.lastPathComponent,
                     "size": info.st_size, "origin": "Moze Mac", "originKind": "workspace",
                     "modified": Int64(info.st_mtimespec.tv_sec) * 1000 + Int64(info.st_mtimespec.tv_nsec / 1_000_000)])
      }
    }
    return rows
  }

  private func mutateWorkspaceFile(_ args: [String: Any]) throws -> [String: Any] {
    let root = try userWorkspaceRoot()
    guard let expected = args["workspaceRoot"] as? String, expected == root.path,
          let operation = args["operation"] as? String else {
      throw Self.error("工作区已切换，请刷新文件列表。")
    }
    let restoring = operation == "restore"
    let parts = try workspaceParts(args["path"] as? String ?? "", under: root, restoring: restoring)
    let sourceName = parts.last!
    let sourceParts = Array(parts.dropLast())
    let src = try scopedFolder(root, sourceParts)
    defer { Darwin.close(src) }
    let before = try mutationFile(src, name: sourceName, args: args)
    var leaf = sourceName, location = sourceParts, autoName = false, newBin: String?
    switch operation {
    case "rename":
      leaf = (args["newName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !leaf.isEmpty, leaf.utf8.count <= 255, safeLeaf(leaf) == leaf, leaf != ".workspaces.json" else {
        throw Self.error("文件名无效。")
      }
      if leaf == sourceName { return ["name": leaf, "path": root.appendingPathComponent(parts.joined(separator: "/")).path] }
    case "copy", "move":
      location = try workspaceParts(args["directory"] as? String ?? "", under: root, allowRoot: true)
      guard operation == "copy" || location != sourceParts else { throw Self.error("文件已在此目录。") }
      autoName = true
    case "trash":
      let trash = try scopedFolder(root, sourceParts + [".moze-trash"], create: true)
      defer { Darwin.close(trash) }
      let token = UUID().uuidString
      guard Darwin.mkdirat(trash, token, 0o700) == 0 else { throw saveError(errno) }
      newBin = token
      location = sourceParts + [".moze-trash", token]
    case "restore":
      location = Array(sourceParts.dropLast(2))
      autoName = true
    default:
      throw Self.error("文件操作不受支持。")
    }
    var committed = false
    defer {
      if !committed, let token = newBin, let trash = try? scopedFolder(root, sourceParts + [".moze-trash"]) {
        Darwin.unlinkat(trash, token, AT_REMOVEDIR)
        Darwin.close(trash)
      }
    }
    let dst = try scopedFolder(root, location)
    defer { Darwin.close(dst) }
    func result(_ name: String) -> [String: Any] {
      ["name": name, "path": root.appendingPathComponent((location + [name]).joined(separator: "/")).path]
    }
    func checkSource() throws {
      let current = try mutationFile(src, name: sourceName, args: args)
      guard sameFile(before, current) else { throw Self.error("文件已变更，请刷新列表。") }
    }
    if operation == "copy" {
      let input = Darwin.openat(src, sourceName, O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | O_RDONLY)
      guard input >= 0 else { throw Self.error("文件无法读取。") }
      defer { Darwin.close(input) }
      let saved = try publishFile(in: dst, name: leaf) { output in
        _ = try copyRegularFile(input, before: before, target: output)
        try checkSource()
        return true
      }
      guard let saved else { throw Self.error("文件未保存。") }
      return result(saved)
    }
    for index in 0...(autoName ? 128 : 0) {
      let name = index == 0 ? leaf : numberedFile(leaf, index: index)
      try checkSource()
      if Darwin.renameatx_np(src, sourceName, dst, name, UInt32(RENAME_EXCL)) == 0 {
        committed = true
        if restoring, let bin = sourceParts.last, let trash = try? scopedFolder(root, location + [".moze-trash"]) {
          Darwin.unlinkat(trash, bin, AT_REMOVEDIR)
          Darwin.close(trash)
        }
        return result(name)
      }
      guard errno == EEXIST else { throw saveError(errno) }
    }
    throw Self.error("同名文件已存在，请更换文件名。")
  }

  private func resolveAllowedFile<T>(_ args: [String: Any], workspaceOnly: Bool,
                                     use: (URL, Int32, stat) throws -> T) throws -> T {
    let path = args["path"] as? String ?? ""
    let user = try userWorkspaceRoot()
    if let expected = args["workspaceRoot"] as? String, expected != user.path {
      throw Self.error("工作区已切换，请刷新文件列表。")
    }
    let base: URL
    if path.hasPrefix(user.path + "/") { base = user }
    else if !workspaceOnly { base = try dataWorkspaceRoot() }
    else { throw Self.error("文件不在当前工作区。") }
    let parts = try workspaceParts(path, under: base)
    let parent = try scopedFolder(base, Array(parts.dropLast()))
    defer { Darwin.close(parent) }
    let info = try mutationFile(parent, name: parts.last!, args: args)
    return try use(URL(fileURLWithPath: path), parent, info)
  }

  private func renameWorkspaceFile(_ args: [String: Any]) throws -> [String: Any] {
    var request = args
    request["operation"] = "rename"
    if request["workspaceRoot"] == nil { request["workspaceRoot"] = try userWorkspaceRoot().path }
    return try mutateWorkspaceFile(request)
  }

  private func deleteWorkspaceFile(_ args: [String: Any]) throws -> Bool {
    var request = args
    request["operation"] = "trash"
    if request["workspaceRoot"] == nil { request["workspaceRoot"] = try userWorkspaceRoot().path }
    _ = try mutateWorkspaceFile(request)
    return true
  }

  private func shareWorkspaceFile(_ args: [String: Any]) throws -> Bool {
    let target = try resolveAllowedFile(args, workspaceOnly: true) { url, _, _ in url }
    DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([target]) }
    return true
  }

  private func openWorkspaceFile(_ args: [String: Any]) throws -> Any? {
    let target = try resolveAllowedFile(args, workspaceOnly: false) { url, _, _ in url }
    DispatchQueue.main.async { NSWorkspace.shared.open(target) }
    return NSNull()
  }

  private func readWorkspaceFilePreview(_ args: [String: Any]) throws -> String? {
    try resolveAllowedFile(args, workspaceOnly: false) { target, parent, selected in
      let fd = Darwin.openat(parent, target.lastPathComponent, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
      guard fd >= 0 else { throw Self.error("文件已移动或不可用。") }
      let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? input.close() }
      var opened = stat()
      guard Darwin.fstat(fd, &opened) == 0, sameFile(selected, opened) else {
        throw Self.error("文件已变化，请刷新列表。")
      }
      let capped = try input.read(upToCount: 64 * 1024) ?? Data()
      let current = try mutationFile(parent, name: target.lastPathComponent, args: args)
      guard sameFile(selected, current) else { throw Self.error("文件已变化，请刷新列表。") }
      let text = String(data: capped, encoding: .utf8) ?? String(decoding: capped, as: UTF8.self)
      return String(text.prefix(20_000))
    }
  }

  private func chatDraftKey(_ prefix: String, _ args: [String: Any]) -> String {
    let workspace = args["draftWorkspace"] as? String ?? "local"
    let ids = ["botId", "groupId", "threadId"].map { args[$0] as? String ?? "" }
    return "moze.v2.\(prefix)." + ([workspace] + ids).map { "\($0.utf16.count)#\($0)" }.joined()
  }

  private func readChatDraft(_ prefix: String, _ args: [String: Any]) -> String? {
    let defaults = UserDefaults.standard
    if let current = defaults.string(forKey: chatDraftKey(prefix, args)) { return current }
    guard (args["draftWorkspace"] as? String ?? "local") == "local" else { return nil }
    let ids = ["botId", "groupId", "threadId"].map { args[$0] as? String ?? "" }
    return defaults.string(forKey: prefix + "." + ids.joined(separator: ":"))
  }

  private func chatDraftThumbnail(path: String) throws -> Any? {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return NSNull() }
    let fileName = URL(fileURLWithPath: trimmed).lastPathComponent
    guard !fileName.isEmpty, !fileName.contains("..") else { return NSNull() }
    let attachDir = try dataWorkspaceRoot().appendingPathComponent("attachments", isDirectory: true).standardizedFileURL
    let localFile = attachDir.appendingPathComponent(fileName).standardizedFileURL
    let rawData: Data
    if localFile.deletingLastPathComponent().path == attachDir.path,
       let onDisk = try? Data(contentsOf: localFile, options: .mappedIfSafe) {
      rawData = onDisk
    } else {
      rawData = try requestData("GET", "/api/attachments/\(safe(fileName))")
    }
    guard let png = makeThumbnailData(data: rawData, maxDimension: 320, asPng: true) else { return NSNull() }
    return FlutterStandardTypedData(bytes: png)
  }

  private func searchMessages(query: String) throws -> [[String: Any]] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    let q = String(trimmed.prefix(256)).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    let root = try request("GET", "/api/search?q=\(q)&limit=20")
    return (root["hits"] as? [[String: Any]] ?? []).prefix(20).compactMap { hit in
      let threadId = (hit["threadId"] as? String) ?? (hit["thread"] as? String) ?? ""
      let botId = (hit["botId"] as? String) ?? (hit["bot"] as? String) ?? ""
      let messageId = firstString(hit, keys: ["messageId", "msgId", "id"])
      let title = firstString(hit, keys: ["botName", "name", "title", "author", "kind"])
      let snippet = firstString(hit, keys: ["snippet", "text", "preview", "content", "message", "excerpt"])
      if title.isEmpty && snippet.isEmpty { return nil }
      return ["botId": botId, "threadId": threadId, "messageId": messageId, "title": title, "snippet": snippet]
    }
  }

  private func firstString(_ dict: [String: Any], keys: [String]) -> String {
    for k in keys {
      if let s = dict[k] as? String, !s.isEmpty, s != "null" { return s }
    }
    return ""
  }

  private func respondChatCard(_ args: [String: Any]) throws -> String {
    let threadId = try key(args["threadId"])
    let requestId = args["requestId"] as? String ?? ""
    let behavior = args["behavior"] as? String ?? ""
    let botId = args["botId"] as? String ?? ""
    if behavior == "allow", let allowKey = args["allowKey"] as? String, !allowKey.isEmpty, !botId.isEmpty {
      _ = try request("POST", "/api/bots/\(key(botId))/always-allow", body: ["threadId": threadId, "allowKey": allowKey])
    }
    var body: [String: Any] = ["requestId": requestId, "behavior": behavior]
    if let msg = args["message"] as? String { body["message"] = msg }
    if args["always"] as? Bool == true { body["always"] = true }
    if args["rememberCommand"] as? Bool == true { body["rememberCommand"] = true }
    if let sha = args["reviewedSha256"] as? String { body["reviewedSha256"] = sha }
    let res = try request("POST", "/api/threads/\(threadId)/respond", body: body)
    let data = try JSONSerialization.data(withJSONObject: res)
    return String(data: data, encoding: .utf8) ?? "{}"
  }

  private func dismissChatCard(_ args: [String: Any]) throws -> String {
    let botId = try key(args["botId"])
    let threadId = try key(args["threadId"])
    let messageId = try key(args["messageId"])
    let res = try request("PATCH", "/api/bots/\(botId)/cards/\(messageId)", body: ["threadId": threadId, "dismissed": true])
    let data = try JSONSerialization.data(withJSONObject: res)
    return String(data: data, encoding: .utf8) ?? "{}"
  }

  private func pressChatWidget(_ args: [String: Any]) throws -> Any? {
    let threadId = try key(args["threadId"])
    let groupId = args["groupId"] as? String ?? ""
    let messageId = args["messageId"] as? String ?? ""
    let ref = args["ref"] as? String ?? ""
    let rev = (args["rev"] as? NSNumber)?.intValue ?? 0
    var action: [String: Any] = ["messageId": messageId, "ref": ref, "rev": rev]
    if let values = args["values"] as? [String: Any], !values.isEmpty { action["values"] = values }
    let path = groupId.isEmpty ? "/api/bots/\(try key(args["botId"]))/messages" : "/api/groups/\(try key(groupId))/messages"
    let sent = try request("POST", path, body: [
      "threadId": threadId,
      "text": "",
      "sendId": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
      "widgetAction": action,
    ])
    return (sent["message"] as? [String: Any])?["id"] ?? NSNull()
  }

  private func widgetFile(keyName: String, prefix: String = "") throws -> URL {
    let clean = keyName.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "", options: .regularExpression)
    guard !clean.isEmpty else { throw Self.error("Invalid widget key") }
    let dir = try dataWorkspaceRoot().appendingPathComponent("widgets", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("\(prefix)\(String(clean.prefix(80))).json")
  }

  private func widgetState(keyName: String) throws -> [String: Any] {
    let file = try widgetFile(keyName: keyName, prefix: "state-")
    guard let data = try? Data(contentsOf: file),
          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
    return obj
  }

  private func saveWidgetState(keyName: String, state: [String: Any]) throws -> [String: Any] {
    let file = try widgetFile(keyName: keyName, prefix: "state-")
    let data = try JSONSerialization.data(withJSONObject: state)
    try data.write(to: file, options: .atomic)
    return state
  }

  private func widgetPayload(id: String) throws -> Any? {
    let file = try widgetFile(keyName: id)
    guard let data = try? Data(contentsOf: file),
          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return NSNull() }
    return obj
  }

  private func chatAppDocument(_ args: [String: Any]) throws -> [String: Any] {
    let threadId = try key(args["threadId"])
    let messageId = try key(args["messageId"])
    let rev = (args["rev"] as? NSNumber)?.intValue
    let suffix = rev.map { "?rev=\($0)" } ?? ""
    return try request("GET", "/api/threads/\(threadId)/messages/\(messageId)/app\(suffix)")
  }

  private func openIuiHtml(_ args: [String: Any]) throws -> Bool {
    let html = (args["html"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !html.isEmpty else { throw Self.error("此交互卡片没有 HTML 内容。") }
    let previewDir = try supportDirectory().appendingPathComponent("previews", isDirectory: true)
    try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
    let file = previewDir.appendingPathComponent("iui-\(UUID().uuidString).html")
    try Data(html.utf8).write(to: file, options: .atomic)
    DispatchQueue.main.async { NSWorkspace.shared.open(file) }
    return true
  }

  private func openExternalUrl(raw: String) throws -> Any? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalized = trimmed.lowercased().hasPrefix("www.") ? "https://\(trimmed)" : trimmed
    guard let url = URL(string: normalized),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          url.host?.isEmpty == false else {
      throw Self.error("不支持的链接地址")
    }
    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
    return NSNull()
  }

  private var isCommunityByo: Bool {
    (Bundle.main.object(forInfoDictionaryKey: "MozeRuntimeProfile") as? String) == "community-byo"
  }

  private static let byoLocalMessage = "公开社区版不内置推理运行时或模型；请连接你自行运行的兼容服务。"

  private func localLlmModelsDir() throws -> URL {
    let dir = try supportDirectory().appendingPathComponent("models", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func localLlmBinaryPath() -> String? {
    guard !isCommunityByo else { return nil }
    var candidates: [String] = []
    candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/llama-server").path)
    if let res = Bundle.main.resourceURL?.appendingPathComponent("bin/llama-server").path {
      candidates.append(res)
    }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    candidates.append(contentsOf: [
      "\(home)/human-style-trainer/llama.cpp/build/bin/llama-server",
      "/opt/homebrew/bin/llama-server",
      "/usr/local/bin/llama-server",
    ])
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  private func localLlmDiscoverModels() -> [[String: Any]] {
    let fm = FileManager.default
    var dirs: [(String, String, Bool)] = []
    if let appDir = try? localLlmModelsDir().path {
      dirs.append(("app_external", appDir, true))
    }
    let trainerOut = "\(fm.homeDirectoryForCurrentUser.path)/human-style-trainer/out"
    dirs.append(("trainer", trainerOut, false))
    var seen = Set<String>()
    var rows: [[String: Any]] = []
    for (loc, dir, deletable) in dirs {
      guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
      for name in items.sorted() where name.lowercased().hasSuffix(".gguf") {
        let full = URL(fileURLWithPath: dir).appendingPathComponent(name).standardizedFileURL.path
        guard seen.insert(full).inserted,
              let attrs = try? fm.attributesOfItem(atPath: full),
              let bytes = attrs[.size] as? NSNumber else { continue }
        let gb = (Double(truncating: bytes) / (1024.0 * 1024.0 * 1024.0) * 100.0).rounded() / 100.0
        rows.append([
          "path": full,
          "name": name,
          "sizeBytes": bytes.int64Value,
          "sizeGb": gb,
          "location": loc,
          "deletable": deletable,
        ])
      }
    }
    return rows
  }

  private func localLlmProbeHealth() -> Bool {
    guard let url = URL(string: "http://127.0.0.1:8891/health") else { return false }
    var req = URLRequest(url: url, timeoutInterval: 0.8)
    req.httpMethod = "GET"
    let sem = DispatchSemaphore(value: 0)
    var ok = false
    requestSession.dataTask(with: req) { _, resp, _ in
      ok = (resp as? HTTPURLResponse)?.statusCode == 200
      sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + 1.0)
    return ok
  }

  private func localLlmStatus() throws -> [String: Any] {
    if isCommunityByo {
      return ["supported": false, "managed": false, "byoOnly": true,
              "state": "needs_configuration", "models": [] as [String], "autoStart": false]
    }
    let binary = localLlmBinaryPath()
    let models = localLlmDiscoverModels()
    localLlmLock.lock()
    let child = localLlmProcess
    let activePath = localLlmActiveModelPath
    let lastErr = localLlmLastError
    localLlmLock.unlock()

    let running = child?.isRunning == true
    let healthy = localLlmProbeHealth()
    let state: String = healthy ? "ready" : (running ? "starting" : (lastErr != nil ? "error" : "stopped"))
    let saved = UserDefaults.standard.string(forKey: "moze.localLlm.selectedModel")
    let selected = [activePath, saved, models.first?["path"] as? String]
      .compactMap { $0 }
      .first { FileManager.default.fileExists(atPath: $0) }
    let savedCtx = UserDefaults.standard.integer(forKey: "moze.localLlm.ctxSize")
    let ctxSize = savedCtx > 0 ? savedCtx : 8192
    let modelsDirPath = (try? localLlmModelsDir().path) ?? ""
    return [
      "supported": binary != nil,
      "state": state,
      "endpoint": "http://127.0.0.1:8891/v1",
      "ctxSize": ctxSize,
      "pid": running ? (child?.processIdentifier ?? -1) : NSNull(),
      "rssMb": NSNull(),
      "activeModelPath": selected as Any? ?? NSNull(),
      "activeModelName": selected.map { URL(fileURLWithPath: $0).lastPathComponent } as Any? ?? NSNull(),
      "lastError": lastErr as Any? ?? NSNull(),
      "autoStart": UserDefaults.standard.bool(forKey: "moze.localLlm.autoStart"),
      "binaryPath": binary as Any? ?? NSNull(),
      "modelsDir": modelsDirPath,
      "models": models,
      "logs": [],
    ]
  }

  private func startLocalLlm(modelPath: String?, ctxSize requestedCtx: Int? = nil) throws -> [String: Any] {
    guard !isCommunityByo else { throw Self.error(Self.byoLocalMessage) }
    guard let binary = localLlmBinaryPath() else {
      throw Self.error("当前 Mac 未找到 llama-server 可执行文件")
    }
    let models = localLlmDiscoverModels()
    let saved = UserDefaults.standard.string(forKey: "moze.localLlm.selectedModel")
    guard let chosen = [modelPath, saved, models.first?["path"] as? String]
      .compactMap({ $0 })
      .first(where: { $0.lowercased().hasSuffix(".gguf") && FileManager.default.fileExists(atPath: $0) }) else {
      throw Self.error("未找到 .gguf 模型文件")
    }
    let savedCtx = UserDefaults.standard.integer(forKey: "moze.localLlm.ctxSize")
    let effectiveCtx = max(2048, min(32768, requestedCtx ?? (savedCtx > 0 ? savedCtx : 8192)))
    stopLocalLlm()
    UserDefaults.standard.set(chosen, forKey: "moze.localLlm.selectedModel")
    UserDefaults.standard.set(effectiveCtx, forKey: "moze.localLlm.ctxSize")

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: binary)
    proc.arguments = [
      "--model", chosen,
      "--alias", "human-friend-q35-4b",
      "--host", "127.0.0.1",
      "--port", "8891",
      "--ctx-size", "\(effectiveCtx)",
      "--batch-size", "512",
      "--ubatch-size", "256",
      "--flash-attn", "on",
      "--cache-type-k", "q8_0",
      "--cache-type-v", "q8_0",
      "--cache-reuse", "256",
      "--parallel", "1",
      "--reasoning", "off",
      "--no-warmup",
    ]
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    try proc.run()

    localLlmLock.lock()
    localLlmProcess = proc
    localLlmActiveModelPath = chosen
    localLlmLastError = nil
    localLlmLock.unlock()

    let deadline = Date().addingTimeInterval(45)
    while Date() < deadline {
      if !proc.isRunning {
        localLlmLock.lock()
        localLlmLastError = "llama-server exited with status \(proc.terminationStatus)"
        localLlmProcess = nil
        localLlmLock.unlock()
        break
      }
      if localLlmProbeHealth() { break }
      Thread.sleep(forTimeInterval: 0.25)
    }
    return try localLlmStatus()
  }

  private func stopLocalLlm() {
    localLlmLock.lock()
    let child = localLlmProcess
    localLlmProcess = nil
    localLlmLock.unlock()
    if child?.isRunning == true {
      child?.terminate()
    }
  }

  private func importLocalLlmModel() throws -> Any? {
    guard !isCommunityByo else { throw Self.error(Self.byoLocalMessage) }
    var chosen: URL?
    DispatchQueue.main.sync {
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = false
      panel.title = "选择 GGUF 模型文件"
      if panel.runModal() == .OK {
        chosen = panel.url
      }
    }
    guard let source = chosen else { return NSNull() }
    guard source.path.lowercased().hasSuffix(".gguf") else {
      throw Self.error("请选择 .gguf 格式的量化模型文件")
    }
    let fm = FileManager.default
    let dir = try localLlmModelsDir()
    let dest = dir.appendingPathComponent(source.lastPathComponent)
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .fileResourceIdentifierKey, .contentModificationDateKey]
    // A reused panel URL can cache metadata after the source has changed.
    let incoming = try URL(fileURLWithPath: source.path).resourceValues(forKeys: keys)
    guard incoming.isRegularFile == true, incoming.isSymbolicLink != true,
          let bytes = incoming.fileSize, bytes > 0 else {
      throw Self.error("请选择非空的 .gguf 模型文件。")
    }

    let conflict = Self.error("已存在同名模型。请给新文件改名后再导入。")
    if fm.fileExists(atPath: dest.path) {
      // Identity, not a spelling or byte comparison: APFS aliases, case
      // variants and hard links must never delete the selected source.
      let existing = try dest.resourceValues(forKeys: keys)
      guard existing.isRegularFile == true, existing.isSymbolicLink != true,
            let id = incoming.fileResourceIdentifier, let current = existing.fileResourceIdentifier,
            id.isEqual(current) else { throw conflict }
    } else {
      // Stage under the model directory, on the same volume. Discovery sees
      // only complete .gguf files. Never unlink an existing destination.
      let stage = dir.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
      try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? fm.removeItem(at: stage) }
      let partial = stage.appendingPathComponent("payload")
      do {
        try fm.copyItem(at: source, to: partial)
        let copied = try partial.resourceValues(forKeys: keys)
        let after = try URL(fileURLWithPath: source.path).resourceValues(forKeys: keys)
        guard copied.isRegularFile == true, copied.isSymbolicLink != true, copied.fileSize == bytes,
              after.isRegularFile == true, after.isSymbolicLink != true,
              let beforeId = incoming.fileResourceIdentifier, let afterId = after.fileResourceIdentifier,
              beforeId.isEqual(afterId), after.fileSize == bytes,
              after.contentModificationDate == incoming.contentModificationDate else {
          throw Self.error("模型文件复制不完整。")
        }
      } catch {
        throw Self.error("模型复制失败，请检查文件是否完整和可用空间。")
      }
      // A competing import can win after the first existence check.
      // RENAME_EXCL performs the no-replace check atomically with publication.
      guard Darwin.renamex_np(partial.path, dest.path, UInt32(RENAME_EXCL)) == 0 else {
        if errno == EEXIST { throw conflict }
        throw Self.error("模型保存失败，请检查模型目录。")
      }
    }
    UserDefaults.standard.set(dest.path, forKey: "moze.localLlm.selectedModel")
    return try localLlmStatus()
  }

  private func deleteLocalLlmModel(path: String) throws -> [String: Any] {
    guard !isCommunityByo else { throw Self.error(Self.byoLocalMessage) }
    let dir = try localLlmModelsDir().standardizedFileURL.path
    let target = URL(fileURLWithPath: path).standardizedFileURL
    guard target.path.hasPrefix(dir + "/") else {
      throw Self.error("只能删除应用目录中的模型文件")
    }
    if localLlmActiveModelPath == target.path {
      stopLocalLlm()
      localLlmActiveModelPath = nil
    }
    if FileManager.default.fileExists(atPath: target.path) {
      try FileManager.default.removeItem(at: target)
    }
    return try localLlmStatus()
  }

  private func downloadBoardAttachment(_ args: [String: Any]) throws -> (data: Data, mime: String, name: String) {
    let boardId = try key(args["boardId"])
    let blockId = try key(args["blockId"])
    guard let index = (args["index"] as? NSNumber)?.intValue, (0...19).contains(index) else {
      throw Self.error("Invalid board attachment")
    }
    let rawName = (args["name"] as? String ?? "")
      .replacingOccurrences(of: "[\\\\/\\u{0000}-\\u{001f}]", with: "_", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanName = rawName.isEmpty ? "Attachment" : String(rawName.prefix(130))
    let authToken = try token()
    let url = baseURL.appendingPathComponent("api/moze/boards/\(boardId)/blocks/\(blockId)/files/\(index)")
    var req = URLRequest(url: url, timeoutInterval: 30)
    req.httpMethod = "GET"
    req.setValue("Bearer \(authToken)", forHTTPHeaderField: "authorization")
    let (data, http) = try syncDataTask(req, timeoutSeconds: 35)
    guard http.statusCode == 200 else { throw Self.error("This attachment could not be downloaded") }
    guard data.count <= 110 * 1024 * 1024 else { throw Self.error("This attachment is too large to preview") }
    let mime = http.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first.map(String.init) ?? "application/octet-stream"
    return (data, mime, cleanName)
  }

  private func makeBoardThumbnail(data: Data, mime: String, name: String) -> Data? {
    if mime == "application/pdf" || name.lowercased().hasSuffix(".pdf") {
      guard let doc = PDFDocument(data: data), let page = doc.page(at: 0) else { return nil }
      let img = page.thumbnail(of: NSSize(width: 700, height: 700), for: .mediaBox)
      return encodeImage(img, asPng: false)
    }
    if mime.hasPrefix("image/") {
      return makeThumbnailData(data: data, maxDimension: 700, asPng: false)
    }
    return nil
  }

  private func makeThumbnailData(data: Data, maxDimension: CGFloat, asPng: Bool) -> Data? {
    guard let image = NSImage(data: data) else { return nil }
    let size = image.size
    guard size.width > 0, size.height > 0 else { return nil }
    let longest = max(size.width, size.height)
    let scale = longest > maxDimension ? (maxDimension / longest) : 1.0
    let targetSize = NSSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    let resized = NSImage(size: targetSize)
    resized.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(origin: .zero, size: targetSize), from: NSRect(origin: .zero, size: size), operation: .copy, fraction: 1.0)
    resized.unlockFocus()
    return encodeImage(resized, asPng: asPng)
  }

  private func encodeImage(_ image: NSImage, asPng: Bool) -> Data? {
    guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
    return asPng
      ? rep.representation(using: .png, properties: [:])
      : rep.representation(using: .jpeg, properties: [.compressionFactor: 0.84])
  }

  private func key(_ raw: Any?) throws -> String {
    guard let value = raw as? String, !value.isEmpty, value.range(of: "^[A-Za-z0-9_-]{1,120}$", options: .regularExpression) != nil else { throw Self.error("Invalid identifier") }
    return value
  }
  private func safe(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "" }
  private static func error(_ message: String) -> NSError { NSError(domain: "Moze", code: 2, userInfo: [NSLocalizedDescriptionKey: message]) }

}

// MARK: - Embedded remote desktop

/// A loopback-only HTTP endpoint owned by the Moze app process. ScreenCaptureKit
/// captures the main display as JPEG on demand; CGEvent injects mouse, wheel and
/// keyboard input. The Companion is the only caller and authenticates the paired
/// phone before proxying here, so this never listens beyond 127.0.0.1.
final class MozeDesktopServer {
  private struct Request {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data
  }

  private final class StreamSubscriber {
    let fd: Int32
    let queue: DispatchQueue
    var busy = false
    var pendingH264: [Data] = []
    var drainingH264 = false
    var closed = false
    var needsKeyframe = true

    init(fd: Int32) {
      self.fd = fd
      self.queue = DispatchQueue(label: "app.moze.desktop.sub.\(fd)", qos: .userInteractive)
    }
  }

  private final class H264Encoder {
    private var session: VTCompressionSession?
    private(set) var width: Int = 0
    private(set) var height: Int = 0
    private(set) var fps: Int = 60
    private(set) var bitrate: Int = 10_000_000
    private var ptsValue: Int64 = 0

    func encode(
      _ buffer: CVPixelBuffer,
      width: Int,
      height: Int,
      fps: Int,
      bitrate: Int,
      forceKeyframe: Bool,
      onPacket: @escaping (Data, Int, Int, Bool) -> Void
    ) {
      if session == nil || self.width != width || self.height != height || self.fps != fps || self.bitrate != bitrate {
        reset()
        configure(width: width, height: height, fps: fps, bitrate: bitrate)
      }
      guard let session else { return }
      ptsValue += 1
      let pts = CMTime(value: ptsValue, timescale: CMTimeScale(max(1, fps)))
      let duration = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
      let props: CFDictionary? = forceKeyframe
        ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary)
        : nil
      _ = VTCompressionSessionEncodeFrame(
        session,
        imageBuffer: buffer,
        presentationTimeStamp: pts,
        duration: duration,
        frameProperties: props,
        infoFlagsOut: nil
      ) { status, _, sampleBuffer in
        guard status == noErr,
              let sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer) else { return }
        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
          isKeyframe = !notSync
        }
        var annexB = Data()
        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
          var paramCount = 0
          CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &paramCount,
            nalUnitHeaderLengthOut: nil
          )
          for i in 0..<paramCount {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
              format,
              parameterSetIndex: i,
              parameterSetPointerOut: &ptr,
              parameterSetSizeOut: &size,
              parameterSetCountOut: nil,
              nalUnitHeaderLengthOut: nil
            ) == noErr, let ptr, size > 0 {
              annexB.append(contentsOf: startCode)
              annexB.append(ptr, count: size)
            }
          }
        }
        if let block = CMSampleBufferGetDataBuffer(sampleBuffer) {
          var totalLength = 0
          var dataPointer: UnsafeMutablePointer<Int8>?
          if CMBlockBufferGetDataPointer(
            block,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
          ) == noErr, let dataPointer, totalLength > 4 {
            var offset = 0
            while offset + 4 <= totalLength {
              var nalLenBE: UInt32 = 0
              memcpy(&nalLenBE, dataPointer.advanced(by: offset), 4)
              let nalLen = Int(UInt32(bigEndian: nalLenBE))
              offset += 4
              guard nalLen > 0, offset + nalLen <= totalLength else { break }
              annexB.append(contentsOf: startCode)
              dataPointer.advanced(by: offset).withMemoryRebound(to: UInt8.self, capacity: nalLen) { u8 in
                annexB.append(u8, count: nalLen)
              }
              offset += nalLen
            }
          }
        }
        if !annexB.isEmpty {
          onPacket(annexB, width, height, isKeyframe)
        }
      }
    }

    func reset() {
      if let session {
        VTCompressionSessionInvalidate(session)
        self.session = nil
      }
      width = 0
      height = 0
      ptsValue = 0
    }

    private func configure(width: Int, height: Int, fps: Int, bitrate: Int) {
      var created: VTCompressionSession?
      let status = VTCompressionSessionCreate(
        allocator: nil,
        width: Int32(max(2, width)),
        height: Int32(max(2, height)),
        codecType: kCMVideoCodecType_H264,
        encoderSpecification: nil,
        imageBufferAttributes: nil,
        compressedDataAllocator: nil,
        outputCallback: nil,
        refcon: nil,
        compressionSessionOut: &created
      )
      guard status == noErr, let created else { return }
      VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
      VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
      VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
      VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
      VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps * 4))
      VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 4.0))
      VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrate))
      VTSessionSetProperty(created, key: kVTCompressionPropertyKey_Quality, value: NSNumber(value: 0.85))
      let bytesPerSecLimit = max(bitrate / 4, 2_000_000)
      let limits = [NSNumber(value: bytesPerSecLimit), NSNumber(value: 1)] as CFArray
      VTSessionSetProperty(created, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
      VTCompressionSessionPrepareToEncodeFrames(created)
      self.session = created
      self.width = width
      self.height = height
      self.fps = fps
      self.bitrate = bitrate
    }
  }

  private let port: UInt16
  private let token: String
  private let fileReceiver = MozeFileReceiver()
  private let editor = MozeRemoteEditor()
  private let paste = MozePasteboard()
  private let inputLock = NSLock()
  private let startedAt = Date()
  private let stateLock = NSLock()
  private let captureLock = NSLock()
  private let clientQueue = DispatchQueue(label: "app.moze.desktop.clients", qos: .userInitiated, attributes: .concurrent)
  private var listenFD: Int32 = -1
  private var running = false
  private var lastDisplay: SCDisplay?
  private var lastFilter: SCContentFilter?
  private var filterAt = Date.distantPast
  private var sequence = 0
  private var mouseDown = false
  private var hostShowsCursor = true
  private var lastMouseLocation: CGPoint?
  private let streamQueue = DispatchQueue(label: "app.moze.desktop.stream", qos: .userInteractive)
  private let encodeQueue = DispatchQueue(label: "app.moze.desktop.encode", qos: .userInteractive)
  private let h264Queue = DispatchQueue(label: "app.moze.desktop.h264", qos: .userInteractive)
  private var stream: SCStream?
  private var frameOutput: FrameOutput?
  private var streamMaxWidth = 2_560
  private var streamFps = 60
  private var streamBitrate = 10_000_000
  private var activeWindowId: CGWindowID?
  private var activeWindowPid: pid_t?
  private var activeWindowTitle: String?
  private var activeWindowFrame: CGRect?
  private var activeCaptureRect: CGRect?
  private var activeSourceRect: CGRect?
  private var activeDisplayFrame: CGRect?
  private var lastWindowSyncAt = Date.distantPast
  private var savedWindowFrames: [CGWindowID: CGRect] = [:]
  private var cachedAppIcons: [String: String] = [:]
  private typealias JPEGFrame = (data: Data, width: Int, height: Int, seq: Int, capturedAt: Date)
  private var latestFrame: JPEGFrame?

  // Age at publication, not network latency. A clock rollback invalidates a cache entry.
  private func frameAgeMs(_ frame: JPEGFrame) -> Int {
    let elapsed = Date().timeIntervalSince(frame.capturedAt)
    return elapsed >= 0 ? Int(elapsed * 1000) : Int.max
  }
  private var streamSubscribers: [Int32: StreamSubscriber] = [:]
  private var h264Subscribers: [Int32: StreamSubscriber] = [:]
  private var h264Encoder: H264Encoder?
  private var forceNextKeyframe = false
  private var streamStarting = false
  private var encodingFrame = false
  private var encodingH264 = false
  private var lastFrameRequest = Date.distantPast
  private var idleTimer: DispatchSourceTimer?
  // Refresh only the already-authorized active stream and its exact crop.
  private var stillSource: (SCContentFilter, SCStreamConfiguration)?
  private var lastSampleTick = 0.0
  private var samplingStill = false

  init(port: UInt16, token: String) {
    self.port = port
    self.token = token
  }

  func start() -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(port).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0, listen(fd, 16) == 0 else {
      NSLog("[MozeMac] desktop bind/listen failed on %d errno=%d", Int(port), errno)
      close(fd)
      return false
    }
    stateLock.lock()
    listenFD = fd
    running = true
    stateLock.unlock()
    Thread.detachNewThread { [weak self] in self?.acceptLoop() }
    startIdleTimer()
    return true
  }

  func stop() {
    stateLock.lock()
    let fd = listenFD
    listenFD = -1
    running = false
    stateLock.unlock()
    if fd >= 0 { close(fd) }
    idleTimer?.cancel()
    idleTimer = nil
    closeAllStreamSubscribers()
    stopStream()
  }

  private func closeAllStreamSubscribers() {
    captureLock.lock()
    let subs = Array(streamSubscribers.values) + Array(h264Subscribers.values)
    streamSubscribers.removeAll()
    h264Subscribers.removeAll()
    captureLock.unlock()
    for sub in subs {
      sub.closed = true
      close(sub.fd)
    }
  }

  func info() -> [String: Any] {
    stateLock.lock(); let isRunning = running; stateLock.unlock()
    let bounds = CGDisplayBounds(lastDisplay?.displayID ?? CGMainDisplayID())
    return [
      "ok": true,
      "available": true,
      "server": "moze-desktop/1",
      "port": Int(port),
      "running": isRunning,
      "streaming": streamRunning(),
      "screenRecording": CGPreflightScreenCaptureAccess(),
      "accessibility": AXIsProcessTrusted(),
      "width": Int(bounds.width.rounded()),
      "height": Int(bounds.height.rounded()),
      "pixelWidth": lastDisplay?.width ?? 0,
      "pixelHeight": lastDisplay?.height ?? 0,
      "home": NSHomeDirectory(),
      "startedAt": Int(startedAt.timeIntervalSince1970 * 1000),
    ]
  }

  func requestPermissions() -> [String: Any] {
    var screen = CGPreflightScreenCaptureAccess()
    var accessibility = false
    DispatchQueue.main.async {
      NSApp.activate(ignoringOtherApps: true)
      // Open the exact pane so the person does not have to hunt for it.
      if let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
        NSWorkspace.shared.open(pane)
      }
      if !screen {
        // On current macOS the ScreenCaptureKit content request is what makes
        // the system TCC prompt appear; the legacy preflight call alone may not.
        Task { _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
      }
      accessibility = AXIsProcessTrustedWithOptions([
        kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true,
      ] as CFDictionary)
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
        if !accessibility, let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
          NSWorkspace.shared.open(pane)
        }
      }
    }
    if Thread.isMainThread {
      screen = CGRequestScreenCaptureAccess()
    }
    NSLog("[MozeMac] permission request screen=%d accessibility=%d", screen ? 1 : 0, accessibility ? 1 : 0)
    return [
      "ok": true,
      "screenRecording": CGPreflightScreenCaptureAccess(),
      "accessibility": AXIsProcessTrusted(),
      "restartRequired": true,
      "hint": "Mac 已打开“系统设置 → 隐私与安全性”。若列表里没有 Moze，请点列表下方的 + 号，按 Cmd+Shift+G 输入 \(Bundle.main.bundleURL.path) 添加，再打开开关；两项都打开后退出并重新打开 Moze。",
    ]
  }

  private func acceptLoop() {
    while true {
      stateLock.lock(); let fd = listenFD; stateLock.unlock()
      guard fd >= 0 else { return }
      var address = sockaddr()
      var length = socklen_t(MemoryLayout<sockaddr>.size)
      let client = withUnsafeMutablePointer(to: &address) { pointer in
        accept(fd, pointer, &length)
      }
      if client < 0 {
        if errno == EINTR { continue }
        return
      }
      clientQueue.async { [weak self] in self?.serve(client) }
    }
  }

  private func serve(_ client: Int32) {
    var keepOpen = false
    defer {
      if !keepOpen { close(client) }
    }
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var noSignal: Int32 = 1
    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    var noDelay: Int32 = 1
    setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
    guard let request = readRequest(client) else { return }
    keepOpen = handle(client, request)
  }

  private func readRequest(_ client: Int32) -> Request? {
    let delimiter = Data("\r\n\r\n".utf8)
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while data.range(of: delimiter) == nil {
      let count = recv(client, &buffer, buffer.count, 0)
      if count <= 0 { return nil }
      data.append(buffer, count: count)
      if data.count > 256 * 1024 { return nil }
    }
    guard let headerEnd = data.range(of: delimiter) else { return nil }
    let headData = data.subdata(in: data.startIndex..<headerEnd.lowerBound)
    var rest = data.subdata(in: headerEnd.upperBound..<data.endIndex)
    guard let head = String(data: headData, encoding: .utf8) else { return nil }
    let lines = head.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return nil }
    let parts = requestLine.split(separator: " ")
    guard parts.count >= 2 else { return nil }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      headers[name] = value
    }
    let contentLength = Int(headers["content-length"] ?? "0") ?? 0
    let limit = parts[1] == "/upload" ? 384 * 1024 : 64 * 1024
    guard contentLength >= 0 && contentLength <= limit else { return nil }
    while rest.count < contentLength {
      let count = recv(client, &buffer, buffer.count, 0)
      if count <= 0 { return nil }
      rest.append(buffer, count: count)
      if rest.count > limit { return nil }
    }
    let target = String(parts[1])
    let targetParts = target.split(separator: "?", maxSplits: 1)
    var query: [String: String] = [:]
    if targetParts.count == 2 {
      for item in targetParts[1].split(separator: "&") {
        let pair = item.split(separator: "=", maxSplits: 1)
        if pair.count == 1 { query[String(pair[0])] = "" }
        else { query[String(pair[0])] = String(pair[1]).removingPercentEncoding ?? String(pair[1]) }
      }
    }
    return Request(
      method: String(parts[0]).uppercased(),
      path: String(targetParts[0]),
      query: query,
      headers: headers,
      body: rest.prefix(contentLength)
    )
  }

  private func handle(_ client: Int32, _ request: Request) -> Bool {
    guard request.headers["x-moze-desktop-token"] == token else {
      replyJSON(client, status: 401, ["ok": false, "code": "desktop_unauthorized", "error": "unauthorized"])
      return false
    }
    switch (request.method, request.path) {
    case ("GET", "/health"):
      replyJSON(client, status: 200, ["ok": true])
    case ("GET", "/info"):
      if CGPreflightScreenCaptureAccess() {
        Task { [weak self] in _ = try? await self?.contentFilter(maxWidth: 1_440) }
      }
      replyJSON(client, status: 200, info())
    case ("GET", "/windows"):
      let semaphore = DispatchSemaphore(value: 0)
      Task { [weak self] in
        let result = await self?.listWindows() ?? ["ok": false, "windows": []]
        self?.replyJSON(client, status: 200, result)
        semaphore.signal()
      }
      _ = semaphore.wait(timeout: .now() + 8)
    case ("POST", "/window/focus"):
      let object = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
      let windowId = (object["windowId"] as? NSNumber)?.intValue ?? 0
      let pid = (object["pid"] as? NSNumber)?.intValue
      let fitAspect = (object["fitAspect"] as? NSNumber)?.doubleValue
      let restore = (object["restore"] as? Bool) ?? (windowId <= 0)
      let semaphore = DispatchSemaphore(value: 0)
      Task { [weak self] in
        let result = await self?.focusWindow(windowId: windowId, pid: pid, fitAspect: fitAspect, restore: restore) ?? ["ok": false]
        self?.replyJSON(client, status: 200, result)
        semaphore.signal()
      }
      _ = semaphore.wait(timeout: .now() + 8)
    case ("POST", "/request-permissions"):
      replyJSON(client, status: 200, requestPermissions())
    case ("GET", "/h264"):
      guard CGPreflightScreenCaptureAccess() else {
        replyJSON(client, status: 503, [
          "ok": false,
          "code": "screen_recording_denied",
          "screenRecording": false,
          "error": "Mac 还没有授予屏幕录制权限",
        ])
        return false
      }
      let requestedWidth = max(640, min(2_560, Int(request.query["maxWidth"] ?? request.query["width"] ?? "") ?? 2_560))
      let requestedFps = max(15, min(60, Int(request.query["fps"] ?? "") ?? 60))
      let requestedBitrate = max(1_000_000, min(20_000_000, Int(request.query["bitrate"] ?? "") ?? 10_000_000))
      var noDelay: Int32 = 1
      setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
      var sendBuf: Int32 = 512 * 1024
      setsockopt(client, SOL_SOCKET, SO_SNDBUF, &sendBuf, socklen_t(MemoryLayout<Int32>.size))
      var zeroRecvTimeout = timeval(tv_sec: 0, tv_usec: 0)
      setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &zeroRecvTimeout, socklen_t(MemoryLayout<timeval>.size))
      var streamSendTimeout = timeval(tv_sec: 15, tv_usec: 0)
      setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &streamSendTimeout, socklen_t(MemoryLayout<timeval>.size))
      let head = "HTTP/1.1 200 OK\r\n"
        + "Content-Type: application/octet-stream\r\n"
        + "Cache-Control: no-store\r\n"
        + "Connection: close\r\n\r\n"
      guard sendAll(client, Data(head.utf8)) else { return false }
      let subscriber = StreamSubscriber(fd: client)
      subscriber.needsKeyframe = true
      withCaptureLock {
        lastFrameRequest = Date()
        h264Subscribers[client] = subscriber
        forceNextKeyframe = true
      }
      Task { [weak self] in
        await self?.startStreamIfNeeded(maxWidth: requestedWidth, fps: requestedFps, bitrate: requestedBitrate)
      }
      return true
    case ("GET", "/stream"):
      guard CGPreflightScreenCaptureAccess() else {
        replyJSON(client, status: 503, [
          "ok": false,
          "code": "screen_recording_denied",
          "screenRecording": false,
          "error": "Mac 还没有授予屏幕录制权限",
        ])
        return false
      }
      let requestedWidth = max(480, min(2_560, Int(request.query["maxWidth"] ?? "") ?? 1_280))
      var zeroRecvTimeout = timeval(tv_sec: 0, tv_usec: 0)
      setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &zeroRecvTimeout, socklen_t(MemoryLayout<timeval>.size))
      var streamSendTimeout = timeval(tv_sec: 15, tv_usec: 0)
      setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &streamSendTimeout, socklen_t(MemoryLayout<timeval>.size))
      let head = "HTTP/1.1 200 OK\r\n"
        + "Content-Type: multipart/x-mixed-replace; boundary=moze-frame\r\n"
        + "Cache-Control: no-store\r\n"
        + "Connection: close\r\n\r\n"
      guard sendAll(client, Data(head.utf8)) else { return false }
      let subscriber = StreamSubscriber(fd: client)
      markFrameRequest()
      captureLock.lock()
      streamSubscribers[client] = subscriber
      let initial = latestFrame
      captureLock.unlock()
      if let initial, frameAgeMs(initial) < 2_000 {
        dispatchFrame(initial, to: subscriber)
      } else {
        Task { [weak self] in
          guard let self else { return }
          if let first = try? await self.captureJPEG(maxWidth: requestedWidth, quality: 0.56) {
            let publish = self.withCaptureLock {
              guard let current = self.latestFrame else {
                self.latestFrame = first
                return true
              }
              guard current.capturedAt < first.capturedAt else { return false }
              self.latestFrame = first
              return true
            }
            if publish {
              self.dispatchFrame(first, to: subscriber)
            }
          }
        }
      }
      Task { [weak self] in
        await self?.startStreamIfNeeded(maxWidth: requestedWidth)
      }
      return true
    case ("GET", "/frame"):
      let maxWidth = max(320, min(2_560, Int(request.query["maxWidth"] ?? "") ?? 1_440))
      let semaphore = DispatchSemaphore(value: 0)
      Task { [weak self] in
        guard let self else { return }
        do {
          let frame = try await self.currentFrame(maxWidth: maxWidth)
          self.replyFrame(client, frame: frame)
        } catch {
          self.replyJSON(client, status: 503, [
            "ok": false,
            "code": self.errorCode(error),
            "screenRecording": CGPreflightScreenCaptureAccess(),
            "error": error.localizedDescription,
          ])
        }
        semaphore.signal()
      }
      _ = semaphore.wait(timeout: .now() + 15)
    case ("POST", "/upload"):
      do {
        let response = try fileReceiver.receive(request.body)
        replyJSON(client, status: 200, response)
      } catch {
        replyJSON(client, status: 400, ["ok": false, "error": error.localizedDescription])
      }
    case ("POST", "/input"):
      guard let object = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
            let events = object["events"] as? [[String: Any]] else {
        replyJSON(client, status: 400, ["ok": false, "error": "events must be a JSON array"])
        return false
      }
      replyJSON(client, status: 200, apply(events: events))
    case ("POST", "/exec"):
      guard let object = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
            let command = object["command"] as? String, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            command.utf8.count <= 8_000 else {
        replyJSON(client, status: 400, ["ok": false, "error": "command must be a non-empty string of at most 8000 bytes"])
        return false
      }
      let seconds = min(900, max(1, (object["timeout_seconds"] as? NSNumber)?.intValue ?? 120))
      let semaphore = DispatchSemaphore(value: 0)
      Task { [weak self] in
        let result = await self?.runCommand(command, seconds: seconds) ?? ["isError": true, "output": "desktop server stopped"]
        self?.replyJSON(client, status: 200, result)
        semaphore.signal()
      }
      _ = semaphore.wait(timeout: .now() + Double(seconds) + 10)
    default:
      replyJSON(client, status: 404, ["ok": false, "error": "no route: \(request.method) \(request.path)"])
    }
    return false
  }

  private func errorCode(_ error: Error) -> String {
    let ns = error as NSError
    return ns.userInfo["code"] as? String ?? (ns.code == 403 ? "screen_recording_denied" : "capture_failed")
  }

  private func streamRunning() -> Bool {
    captureLock.lock(); let value = stream != nil; captureLock.unlock()
    return value
  }

  @discardableResult
  private func withCaptureLock<T>(_ body: () -> T) -> T {
    captureLock.lock()
    defer { captureLock.unlock() }
    return body()
  }

  private func startIdleTimer() {
    let timer = DispatchSource.makeTimerSource(queue: streamQueue)
    timer.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(40))
    timer.setEventHandler { [weak self] in
      guard let self else { return }
      let (idle, hasStream, hasClients) = self.withCaptureLock {
        (
          Date().timeIntervalSince(self.lastFrameRequest),
          self.stream != nil,
          !self.streamSubscribers.isEmpty || !self.h264Subscribers.isEmpty
        )
      }
      // An idle connection is not proof of a fresh capture.
      if hasStream && hasClients { self.refreshStationaryCapture() }
      if hasStream && !hasClients && idle > 30 {
        self.stopStream()
      }
    }
    timer.resume()
    idleTimer = timer
  }

  // ScreenCaptureKit may go quiet on an unchanged desktop. A timer or a
  // re-encoded cached picture is NOT a frame: acquire a new sample instead.
  private func refreshStationaryCapture() {
    let ticket = withCaptureLock { () -> (SCStream, SCContentFilter, SCStreamConfiguration, Double)? in
      guard let stream, let (filter, config) = stillSource, !streamStarting, !samplingStill,
            ProcessInfo.processInfo.systemUptime - lastSampleTick >= 0.55,
            !streamSubscribers.isEmpty || !h264Subscribers.isEmpty else { return nil }
      samplingStill = true
      return (stream, filter, config, lastSampleTick)
    }
    guard let (source, filter, config, tick) = ticket else { return }
    Task { [weak self] in
      guard let self else { return }
      defer { self.withCaptureLock { self.samplingStill = false } }
      guard CGPreflightScreenCaptureAccess(),
            let sample = try? await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: config),
            CMSampleBufferDataIsReady(sample), let frame = CMSampleBufferGetImageBuffer(sample),
            CVPixelBufferGetWidth(frame) == config.width, CVPixelBufferGetHeight(frame) == config.height else { return }
      self.streamQueue.async { [weak self] in
        guard let self, self.withCaptureLock({
          self.stream === source && self.lastSampleTick == tick &&
          (!self.streamSubscribers.isEmpty || !self.h264Subscribers.isEmpty)
        }) else { return }
        self.handleSampleBuffer(frame, source: source, width: config.width, height: config.height)
      }
    }
  }

  private func stopStream() {
    let (current, enc) = withCaptureLock { () -> (SCStream?, H264Encoder?) in
      let s = stream
      let e = h264Encoder
      stream = nil
      frameOutput = nil
      stillSource = nil
      latestFrame = nil
      h264Encoder = nil
      return (s, e)
    }
    h264Queue.async { enc?.reset() }
    if let current { Task { try? await current.stopCapture() } }
  }

  private func markFrameRequest() {
    withCaptureLock { lastFrameRequest = Date() }
  }

  private func startStreamIfNeeded(maxWidth: Int = 2_560, fps: Int = 60, bitrate: Int = 10_000_000, forceRestart: Bool = false) async {
    let boundedWidth = max(480, min(2_560, maxWidth))
    let boundedFps = max(15, min(60, fps))
    let boundedBitrate = max(1_000_000, min(20_000_000, bitrate))
    let (shouldAbort, previous) = withCaptureLock { () -> (Bool, SCStream?) in
      let needsRestart = forceRestart || (stream != nil && (abs(streamMaxWidth - boundedWidth) > 120 || streamFps != boundedFps))
      if (stream != nil && !needsRestart) || streamStarting {
        streamBitrate = boundedBitrate
        return (true, nil)
      }
      let prev = needsRestart ? stream : nil
      if needsRestart {
        stream = nil
        frameOutput = nil
        stillSource = nil
        latestFrame = nil
      }
      streamMaxWidth = boundedWidth
      streamFps = boundedFps
      streamBitrate = boundedBitrate
      streamStarting = true
      return (false, prev)
    }
    if shouldAbort { return }
    if let previous { try? await previous.stopCapture() }
    defer { withCaptureLock { streamStarting = false } }
    do {
      let (filter, _, width, height, sourceRect, captureRect) = try await contentFilter(maxWidth: boundedWidth)
      let showCursor = withCaptureLock { hostShowsCursor }
      let configuration = SCStreamConfiguration()
      configuration.width = width
      configuration.height = height
      configuration.showsCursor = showCursor
      if let sourceRect {
        configuration.sourceRect = sourceRect
        configuration.destinationRect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        configuration.scalesToFit = false
      } else {
        configuration.scalesToFit = true
      }
      configuration.shouldBeOpaque = true
      if #available(macOS 14.0, *) {
        configuration.ignoreShadowsSingleWindow = true
      }
      configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
      configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(boundedFps))
      configuration.queueDepth = 5
      configuration.capturesAudio = false
      let output = FrameOutput { [weak self] source, buffer in self?.handleSampleBuffer(buffer, source: source, width: width, height: height) }
      let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
      try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: streamQueue)
      try await stream.startCapture()
      withCaptureLock {
        self.stream = stream
        self.frameOutput = output
        self.stillSource = (filter, configuration)
        self.lastSampleTick = ProcessInfo.processInfo.systemUptime
        self.activeCaptureRect = captureRect
        self.activeSourceRect = sourceRect
        self.forceNextKeyframe = true
      }
      NSLog("[MozeMac] desktop stream started %dx%d @%dfps sourceRect=%@", width, height, boundedFps, sourceRect.map { NSStringFromRect(NSRectFromCGRect($0)) } ?? "full")
    } catch {
      NSLog("[MozeMac] desktop stream failed: %@", error.localizedDescription)
    }
  }

  private func handleSampleBuffer(_ buffer: CVPixelBuffer, source: SCStream, width: Int, height: Int) {
    let (hasJpeg, hasH264, fps, bitrate, forceKf) = withCaptureLock {
      guard stream === source else { return (false, false, 0, 0, false) }
      lastSampleTick = ProcessInfo.processInfo.systemUptime
      let jpeg = !streamSubscribers.isEmpty || encodingFrame == false && Date().timeIntervalSince(latestFrame?.capturedAt ?? .distantPast) > 1.5
      let h264 = !h264Subscribers.isEmpty
      let kf = forceNextKeyframe
      if h264 && kf { forceNextKeyframe = false }
      return (jpeg, h264, streamFps, streamBitrate, kf)
    }
    if hasH264 {
      encodeH264Frame(buffer, source: source, width: width, height: height, fps: fps, bitrate: bitrate, forceKeyframe: forceKf)
    }
    if hasJpeg {
      encodeFrame(buffer, source: source)
    }
  }

  private func encodeH264Frame(_ buffer: CVPixelBuffer, source: SCStream, width: Int, height: Int, fps: Int, bitrate: Int, forceKeyframe: Bool) {
    let alreadyBusy = withCaptureLock { () -> Bool in
      if encodingH264 {
        if forceKeyframe { forceNextKeyframe = true }
        return true
      }
      encodingH264 = true
      return false
    }
    if alreadyBusy { return }
    h264Queue.async { [weak self] in
      guard let self else { return }
      defer { self.withCaptureLock { self.encodingH264 = false } }
      let encoder = self.withCaptureLock { () -> H264Encoder in
        if let existing = self.h264Encoder { return existing }
        let created = H264Encoder()
        self.h264Encoder = created
        return created
      }
      encoder.encode(buffer, width: width, height: height, fps: fps, bitrate: bitrate, forceKeyframe: forceKeyframe) { [weak self] annexB, w, h, isKeyframe in
        guard let self else { return }
        let seq = self.nextSequence()
        let subs = self.withCaptureLock { () -> [StreamSubscriber] in
          guard self.stream === source else { return [] }
          self.lastFrameRequest = Date()
          return Array(self.h264Subscribers.values)
        }
        if subs.isEmpty { return }
        var packet = Data(capacity: 13 + annexB.count)
        var lenBE = UInt32(annexB.count).bigEndian
        var wBE = UInt16(max(1, min(65_535, w))).bigEndian
        var hBE = UInt16(max(1, min(65_535, h))).bigEndian
        var seqBE = UInt32(truncatingIfNeeded: seq).bigEndian
        let flags: UInt8 = isKeyframe ? 1 : 0
        withUnsafeBytes(of: &lenBE) { packet.append(contentsOf: $0) }
        packet.append(flags)
        withUnsafeBytes(of: &wBE) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: &hBE) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: &seqBE) { packet.append(contentsOf: $0) }
        packet.append(annexB)
        for sub in subs {
          self.dispatchH264Packet(packet, isKeyframe: isKeyframe, to: sub)
        }
      }
    }
  }

  private func dispatchH264Packet(_ packet: Data, isKeyframe: Bool, to subscriber: StreamSubscriber) {
    let shouldStartDrain = withCaptureLock { () -> Bool in
      if subscriber.closed { return false }
      if subscriber.needsKeyframe {
        if !isKeyframe { return false }
        subscriber.needsKeyframe = false
      }
      if subscriber.pendingH264.count >= 4 {
        subscriber.pendingH264.removeAll()
        subscriber.needsKeyframe = true
        forceNextKeyframe = true
        return false
      }
      subscriber.pendingH264.append(packet)
      if subscriber.drainingH264 { return false }
      subscriber.drainingH264 = true
      return true
    }
    guard shouldStartDrain else { return }
    subscriber.queue.async { [weak self] in
      guard let self else { return }
      while true {
        let nextPacket = self.withCaptureLock { () -> Data? in
          if subscriber.closed || subscriber.pendingH264.isEmpty {
            subscriber.drainingH264 = false
            return nil
          }
          return subscriber.pendingH264.removeFirst()
        }
        guard let nextPacket else { return }
        let ok = self.sendAll(subscriber.fd, nextPacket)
        if !ok {
          self.withCaptureLock {
            subscriber.pendingH264.removeAll()
            subscriber.drainingH264 = false
            subscriber.closed = true
            self.h264Subscribers.removeValue(forKey: subscriber.fd)
          }
          close(subscriber.fd)
          return
        }
      }
    }
  }

  private func encodeFrame(_ buffer: CVPixelBuffer, source: SCStream) {
    let quality = withCaptureLock { () -> Double? in
      if encodingFrame { return nil }
      encodingFrame = true
      return streamMaxWidth <= 800 ? 0.48 : 0.58
    }
    guard let quality else { return }
    let capturedAt = Date()
    encodeQueue.async { [weak self] in
      guard let self else { return }
      defer { self.withCaptureLock { self.encodingFrame = false } }
      var image: CGImage?
      guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
            let image, let jpeg = try? self.encodeJPEG(image, quality: quality) else { return }
      let seq = self.nextSequence()
      let frame: JPEGFrame = (jpeg, image.width, image.height, seq, capturedAt)
      let subs = self.withCaptureLock { () -> [StreamSubscriber] in
        guard self.stream === source else { return [] }
        if let current = self.latestFrame, current.capturedAt >= capturedAt { return [] }
        self.latestFrame = frame
        let active = Array(self.streamSubscribers.values)
        if !active.isEmpty { self.lastFrameRequest = Date() }
        return active
      }
      if !subs.isEmpty {
        for sub in subs {
          self.dispatchFrame(frame, to: sub)
        }
      }
    }
  }

  private func dispatchFrame(_ frame: JPEGFrame, to subscriber: StreamSubscriber) {
    captureLock.lock()
    if subscriber.closed || subscriber.busy {
      captureLock.unlock()
      return
    }
    subscriber.busy = true
    captureLock.unlock()
    subscriber.queue.async { [weak self] in
      guard let self else { return }
      var chunk = Data()
      let header = "--moze-frame\r\n"
        + "Content-Type: image/jpeg\r\n"
        + "Content-Length: \(frame.data.count)\r\n"
        + "X-Frame-Width: \(frame.width)\r\n"
        + "X-Frame-Height: \(frame.height)\r\n"
        + "X-Frame-Age-Ms: \(self.frameAgeMs(frame))\r\n"
        + "X-Frame-Seq: \(frame.seq)\r\n\r\n"
      chunk.append(Data(header.utf8))
      chunk.append(frame.data)
      chunk.append(Data("\r\n".utf8))
      let ok = self.sendAll(subscriber.fd, chunk)
      self.captureLock.lock()
      subscriber.busy = false
      if !ok {
        subscriber.closed = true
        self.streamSubscribers.removeValue(forKey: subscriber.fd)
      }
      self.captureLock.unlock()
      if !ok {
        close(subscriber.fd)
      }
    }
  }

  private func currentFrame(maxWidth: Int) async throws -> JPEGFrame {
    markFrameRequest()
    if let cached = withCaptureLock({ latestFrame }), frameAgeMs(cached) < 2_000 {
      return cached
    }
    await startStreamIfNeeded(maxWidth: maxWidth)
    for _ in 0..<5 {
      if let frame = withCaptureLock({ latestFrame }), frameAgeMs(frame) < 2_000 {
        return frame
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    // A still desktop may not produce another ScreenCaptureKit sample.
    let fresh = try await captureJPEG(maxWidth: maxWidth)
    return withCaptureLock {
      if let current = latestFrame, current.capturedAt > fresh.capturedAt { return current }
      latestFrame = fresh
      return fresh
    }
  }

  private final class FrameOutput: NSObject, SCStreamOutput {
    private let handler: (SCStream, CVPixelBuffer) -> Void
    init(_ handler: @escaping (SCStream, CVPixelBuffer) -> Void) {
      self.handler = handler
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
      guard type == .screen, CMSampleBufferDataIsReady(sampleBuffer),
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
            let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
      handler(stream, buffer)
    }
  }

  private func captureJPEG(maxWidth: Int, quality: Double = 0.55) async throws -> JPEGFrame {
    let (filter, display, width, height, sourceRect, captureRect) = try await contentFilter(maxWidth: maxWidth)
    let showCursor = withCaptureLock { hostShowsCursor }
    let configuration = SCStreamConfiguration()
    configuration.width = width
    configuration.height = height
    configuration.showsCursor = showCursor
    if let sourceRect {
      configuration.sourceRect = sourceRect
      configuration.destinationRect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
      configuration.scalesToFit = false
    } else {
      configuration.scalesToFit = true
    }
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    let capturedAt = Date()
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    let jpeg = try encodeJPEG(image, quality: quality)
    let seq = nextSequence()
    withCaptureLock {
      lastDisplay = display
      activeCaptureRect = captureRect
      activeSourceRect = sourceRect
    }
    return (jpeg, image.width, image.height, seq, capturedAt)
  }

  private func appIconBase64(pid: pid_t, bundleId: String) -> String? {
    if !bundleId.isEmpty, let cached = withCaptureLock({ cachedAppIcons[bundleId] }) {
      return cached
    }
    var icon: NSImage?
    if Thread.isMainThread {
      icon = NSRunningApplication(processIdentifier: pid)?.icon
    } else {
      DispatchQueue.main.sync {
        icon = NSRunningApplication(processIdentifier: pid)?.icon
      }
    }
    guard let icon else { return nil }
    let targetSize = NSSize(width: 48, height: 48)
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: 48,
      pixelsHigh: 48,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    )
    guard let rep else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    icon.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
    let b64 = png.base64EncodedString()
    if !bundleId.isEmpty {
      withCaptureLock { cachedAppIcons[bundleId] = b64 }
    }
    return b64
  }

  private func listWindows() async -> [String: Any] {
    guard CGPreflightScreenCaptureAccess() else {
      return ["ok": false, "code": "screen_recording_denied", "windows": []]
    }
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
      let myBundle = Bundle.main.bundleIdentifier ?? ""
      let activeId = withCaptureLock { Int(activeWindowId ?? 0) }
      var rows: [[String: Any]] = []
      var seenIds = Set<CGWindowID>()
      for window in content.windows {
        if window.windowLayer != 0 { continue }
        if window.frame.width < 140 || window.frame.height < 140 { continue }
        let app = window.owningApplication
        let bundleId = app?.bundleIdentifier ?? ""
        if bundleId == myBundle { continue }
        let appName = app?.applicationName ?? ""
        if appName.isEmpty || appName == "Window Server" || appName == "Dock" || appName == "Control Center" {
          continue
        }
        let title = (window.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !window.isOnScreen && title.isEmpty { continue }
        if !seenIds.insert(window.windowID).inserted { continue }
        let pid = app?.processID ?? 0
        var row: [String: Any] = [
          "windowId": Int(window.windowID),
          "pid": Int(pid),
          "appName": appName,
          "bundleId": bundleId,
          "title": title.isEmpty ? appName : title,
          "width": Int(window.frame.width.rounded()),
          "height": Int(window.frame.height.rounded()),
          "onScreen": window.isOnScreen,
        ]
        if let icon = appIconBase64(pid: pid, bundleId: bundleId) {
          row["iconPng"] = icon
        }
        rows.append(row)
      }
      rows.sort {
        let onA = ($0["onScreen"] as? Bool) ?? false
        let onB = ($1["onScreen"] as? Bool) ?? false
        if onA != onB { return onA }
        return (($0["appName"] as? String) ?? "") < (($1["appName"] as? String) ?? "")
      }
      return ["ok": true, "activeWindowId": activeId, "windows": rows]
    } catch {
      return ["ok": false, "error": error.localizedDescription, "windows": []]
    }
  }

  private func axWindow(pid: pid_t, title: String) -> AXUIElement? {
    guard AXIsProcessTrusted() else { return nil }
    let app = AXUIElementCreateApplication(pid)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
          let list = value as? [AXUIElement], !list.isEmpty else { return nil }
    if !title.isEmpty {
      for win in list {
        var titleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
           let axTitle = titleRef as? String, axTitle == title {
          return win
        }
      }
    }
    return list.first
  }

  private func axFrame(of element: AXUIElement) -> CGRect? {
    var posRef: CFTypeRef?
    var sizeRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
          let posVal = posRef, let sizeVal = sizeRef else { return nil }
    var pt = CGPoint.zero
    var sz = CGSize.zero
    guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
          AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz) else { return nil }
    return CGRect(origin: pt, size: sz)
  }

  private func applyAXFrame(_ frame: CGRect, to element: AXUIElement) {
    var pt = frame.origin
    var sz = frame.size
    if let posVal = AXValueCreate(.cgPoint, &pt) {
      AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, posVal)
    }
    if let sizeVal = AXValueCreate(.cgSize, &sz) {
      AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeVal)
    }
  }

  private func focusWindow(windowId: Int, pid: Int?, fitAspect: Double?, restore: Bool) async -> [String: Any] {
    if windowId <= 0 {
      if restore && AXIsProcessTrusted() {
        let saved = withCaptureLock { () -> [CGWindowID: CGRect] in
          let copy = savedWindowFrames
          savedWindowFrames.removeAll()
          return copy
        }
        if !saved.isEmpty, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) {
          for (wid, origRect) in saved {
            if let win = content.windows.first(where: { $0.windowID == wid }),
               let pidVal = win.owningApplication?.processID,
               let ax = axWindow(pid: pidVal, title: win.title ?? "") {
              applyAXFrame(origRect, to: ax)
            }
          }
        }
      }
      let (w, f, b) = withCaptureLock { () -> (Int, Int, Int) in
        activeWindowId = nil
        activeWindowPid = nil
        activeWindowTitle = nil
        activeWindowFrame = nil
        activeCaptureRect = nil
        activeSourceRect = nil
        lastFilter = nil
        return (streamMaxWidth, streamFps, streamBitrate)
      }
      if streamRunning() {
        await startStreamIfNeeded(maxWidth: w, fps: f, bitrate: b, forceRestart: true)
      }
      return ["ok": true, "activeWindowId": 0]
    }
    guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
          let target = content.windows.first(where: { Int($0.windowID) == windowId }) else {
      return ["ok": false, "error": "窗口已关闭或不存在"]
    }
    let ownerPid = target.owningApplication?.processID ?? pid_t(pid ?? 0)
    activateApplication(pid: ownerPid)
    var updatedFrame = target.frame
    if let ax = axWindow(pid: ownerPid, title: target.title ?? "") {
      AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
      AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
      AXUIElementSetAttributeValue(ax, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
      if let aspect = fitAspect, aspect > 0.25 && aspect < 4.0 {
        let alreadySaved = withCaptureLock { savedWindowFrames[target.windowID] != nil }
        if !alreadySaved, let orig = axFrame(of: ax) {
          withCaptureLock { savedWindowFrames[target.windowID] = orig }
        }
        let mainFrame = NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = NSScreen.screens.first?.visibleFrame ?? mainFrame
        let topBarY = max(0, mainFrame.height - (visible.origin.y + visible.height))
        let maxW = max(400.0, visible.width - 24.0)
        let maxH = max(460.0, visible.height - 24.0)
        var targetH: Double
        var targetW: Double
        if aspect < 1.0 {
          targetH = min(maxH, 960.0)
          targetW = (targetH * aspect).rounded()
          if targetW < 380.0 {
            targetW = 380.0
            targetH = min(maxH, (targetW / aspect).rounded())
          }
          if targetW > maxW {
            targetW = maxW
            targetH = (targetW / aspect).rounded()
          }
        } else {
          targetW = min(maxW, 1360.0)
          targetH = (targetW / aspect).rounded()
          if targetH > maxH {
            targetH = maxH
            targetW = (targetH * aspect).rounded()
          }
        }
        let originX = (visible.origin.x + (visible.width - targetW) / 2.0).rounded()
        let originY = (topBarY + (visible.height - targetH) / 2.0).rounded()
        let newRect = CGRect(x: originX, y: originY, width: targetW, height: targetH)
        applyAXFrame(newRect, to: ax)
        try? await Task.sleep(nanoseconds: 140_000_000)
        if let refreshed = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
           let refreshedTarget = refreshed.windows.first(where: { $0.windowID == target.windowID }) {
          updatedFrame = refreshedTarget.frame
        } else if let actual = axFrame(of: ax) {
          updatedFrame = actual
        }
      }
    }
    let (w, f, b) = withCaptureLock { () -> (Int, Int, Int) in
      activeWindowId = target.windowID
      activeWindowPid = ownerPid > 0 ? ownerPid : nil
      activeWindowTitle = target.title ?? ""
      activeWindowFrame = updatedFrame
      activeCaptureRect = updatedFrame
      activeSourceRect = nil
      lastFilter = nil
      filterAt = Date.distantPast
      return (streamMaxWidth, streamFps, streamBitrate)
    }
    if streamRunning() {
      await startStreamIfNeeded(maxWidth: w, fps: f, bitrate: b, forceRestart: true)
    }
    return [
      "ok": true,
      "activeWindowId": Int(target.windowID),
      "width": Int(updatedFrame.width.rounded()),
      "height": Int(updatedFrame.height.rounded()),
    ]
  }

  private func windowTargetSize(windowFrame: CGRect, maxWidth: Int) -> (Int, Int) {
    let sourceW = max(2.0, Double(windowFrame.width))
    let sourceH = max(2.0, Double(windowFrame.height))
    let retinaW = min(Double(maxWidth), sourceW * 2.0)
    let scale = retinaW / sourceW
    var width = max(2, Int((sourceW * scale).rounded()))
    var height = max(2, Int((sourceH * scale).rounded()))
    if height > 2_560 {
      let down = 2_560.0 / Double(height)
      width = max(2, Int((Double(width) * down).rounded()))
      height = 2_560
    }
    if width % 2 == 1 { width += 1 }
    if height % 2 == 1 { height += 1 }
    return (width, height)
  }

  private func displayFor(rect: CGRect, in displays: [SCDisplay]) -> SCDisplay? {
    var best: SCDisplay?
    var bestArea: CGFloat = 0
    for display in displays {
      let inter = rect.intersection(display.frame)
      if !inter.isNull && !inter.isEmpty {
        let area = inter.width * inter.height
        if area > bestArea {
          bestArea = area
          best = display
        }
      }
    }
    return best ?? displays.first
  }

  private func contentFilter(maxWidth: Int) async throws -> (SCContentFilter, SCDisplay, Int, Int, CGRect?, CGRect) {
    let (cachedDisplay, cachedFilter, cachedAt, wid, cachedCaptureRect, cachedSourceRect) = withCaptureLock {
      (lastDisplay, lastFilter, filterAt, activeWindowId, activeCaptureRect, activeSourceRect)
    }
    if wid == nil,
       let display = cachedDisplay,
       let filter = cachedFilter,
       cachedSourceRect == nil,
       Date().timeIntervalSince(cachedAt) < 120 {
      let size = targetSize(display: display, maxWidth: maxWidth)
      let bounds = cachedCaptureRect ?? CGDisplayBounds(display.displayID)
      return (filter, display, size.0, size.1, nil, bounds)
    }
    let content: SCShareableContent
    do {
      content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    } catch {
      let denied = !CGPreflightScreenCaptureAccess()
      throw NSError(domain: "MozeDesktop", code: denied ? 403 : 503, userInfo: [
        NSLocalizedDescriptionKey: denied ? "Mac 还没有授予屏幕录制权限" : "无法读取显示器：\(error.localizedDescription)",
        "code": denied ? "screen_recording_denied" : "content_unavailable",
      ])
    }
    guard let display = content.displays.first else {
      throw NSError(domain: "MozeDesktop", code: 503, userInfo: [
        NSLocalizedDescriptionKey: "找不到可捕获的显示器",
        "code": "no_display",
      ])
    }
    if let wid, let targetWindow = content.windows.first(where: { $0.windowID == wid }) {
      let targetDisplay = displayFor(rect: targetWindow.frame, in: content.displays) ?? display
      let inter = targetWindow.frame.intersection(targetDisplay.frame)
      let captureRect = (!inter.isNull && inter.width >= 10 && inter.height >= 10) ? inter : targetWindow.frame
      if let owningApp = targetWindow.owningApplication {
        // Capture all windows of the owning app cropped to targetWindow's frame so
        // native popovers, context menus (e.g. WeChat Moments like/comment), and
        // dropdown overlays render inside the streamed image with exact 1:1 coordinates.
        let filter = SCContentFilter(display: targetDisplay, including: [owningApp], exceptingWindows: [])
        let sourceRect = CGRect(
          x: captureRect.origin.x - targetDisplay.frame.origin.x,
          y: captureRect.origin.y - targetDisplay.frame.origin.y,
          width: captureRect.width,
          height: captureRect.height
        )
        let size = windowTargetSize(windowFrame: captureRect, maxWidth: maxWidth)
        withCaptureLock {
          lastDisplay = targetDisplay
          activeDisplayFrame = targetDisplay.frame
          activeWindowFrame = captureRect
          activeCaptureRect = captureRect
          activeSourceRect = sourceRect
          lastFilter = filter
          filterAt = Date()
        }
        return (filter, targetDisplay, size.0, size.1, sourceRect, captureRect)
      }
      let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
      withCaptureLock {
        lastDisplay = targetDisplay
        activeDisplayFrame = targetDisplay.frame
        activeWindowFrame = targetWindow.frame
        activeCaptureRect = targetWindow.frame
        activeSourceRect = nil
        lastFilter = filter
        filterAt = Date()
      }
      let size = windowTargetSize(windowFrame: targetWindow.frame, maxWidth: maxWidth)
      return (filter, targetDisplay, size.0, size.1, nil, targetWindow.frame)
    } else if wid != nil {
      withCaptureLock {
        activeWindowId = nil
        activeWindowPid = nil
        activeWindowTitle = nil
        activeWindowFrame = nil
        activeCaptureRect = nil
        activeSourceRect = nil
      }
    }
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let fullBounds = CGDisplayBounds(display.displayID)
    withCaptureLock {
      lastDisplay = display
      activeDisplayFrame = display.frame
      activeCaptureRect = fullBounds
      activeSourceRect = nil
      lastFilter = filter
      filterAt = Date()
    }
    let size = targetSize(display: display, maxWidth: maxWidth)
    return (filter, display, size.0, size.1, nil, fullBounds)
  }

  private func targetSize(display: SCDisplay, maxWidth: Int) -> (Int, Int) {
    let screen = NSScreen.screens.first {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display.displayID
    }
    let backingScale = max(1.0, min(3.0, Double(screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)))
    let sourceWidth = max(2.0, Double(display.width) * backingScale)
    let sourceHeight = max(2.0, Double(display.height) * backingScale)
    let boundedWidth = min(sourceWidth, Double(maxWidth))
    let scale = boundedWidth / sourceWidth
    var width = max(2, Int((sourceWidth * scale).rounded()))
    var height = max(2, Int((sourceHeight * scale).rounded()))
    if width % 2 == 1 { width += 1 }
    if height % 2 == 1 { height += 1 }
    return (width, height)
  }

  private func encodeJPEG(_ image: CGImage, quality: Double) throws -> Data {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
      throw NSError(domain: "MozeDesktop", code: 500, userInfo: [NSLocalizedDescriptionKey: "JPEG 编码器不可用"])
    }
    CGImageDestinationAddImage(destination, image, [
      kCGImageDestinationLossyCompressionQuality: quality,
    ] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw NSError(domain: "MozeDesktop", code: 500, userInfo: [NSLocalizedDescriptionKey: "JPEG 编码失败"])
    }
    return output as Data
  }

  private func nextSequence() -> Int {
    captureLock.lock(); defer { captureLock.unlock() }
    sequence += 1
    return sequence
  }

  private func currentCursorShape() -> String {
    let classify: () -> String = {
      let cur = NSCursor.currentSystem ?? NSCursor.arrow
      if cur == NSCursor.iBeam { return "ibeam" }
      if cur == NSCursor.pointingHand { return "pointer" }
      if cur == NSCursor.resizeLeftRight || cur == NSCursor.resizeLeft || cur == NSCursor.resizeRight {
        return "resizeEW"
      }
      if cur == NSCursor.resizeUpDown || cur == NSCursor.resizeUp || cur == NSCursor.resizeDown {
        return "resizeNS"
      }
      if cur == NSCursor.openHand { return "openHand" }
      if cur == NSCursor.closedHand { return "closedHand" }
      if cur == NSCursor.crosshair { return "crosshair" }
      if cur == NSCursor.operationNotAllowed { return "notAllowed" }
      if cur == NSCursor.arrow { return "arrow" }
      let name = (cur.image.name() ?? "").lowercased()
      if name.contains("nwse") || name.contains("northwestsoutheast") { return "resizeNWSE" }
      if name.contains("nesw") || name.contains("northeastsouthwest") { return "resizeNESW" }
      if name.contains("eastwest") || name.contains("leftright") || name.contains("col-resize") || name.contains("resizeew") {
        return "resizeEW"
      }
      if name.contains("northsouth") || name.contains("updown") || name.contains("row-resize") || name.contains("resizens") {
        return "resizeNS"
      }
      if name.contains("ibeam") || name.contains("text") { return "ibeam" }
      if name.contains("closedhand") || name.contains("grabbing") { return "closedHand" }
      if name.contains("openhand") || name.contains("grab") { return "openHand" }
      if name.contains("pointinghand") || name.contains("hand") || name.contains("pointer") { return "pointer" }
      if name.contains("cross") { return "crosshair" }
      if name.contains("notallowed") || name.contains("forbidden") { return "notAllowed" }
      let hs = cur.hotSpot
      let sz = cur.image.size
      if sz.width >= 16 && sz.height >= 16 && abs(hs.x - sz.width / 2.0) <= 3.5 && abs(hs.y - sz.height / 2.0) <= 3.5 {
        return abs(sz.width - sz.height) > 3.0 ? "resizeEW" : "ibeam"
      }
      return "arrow"
    }
    return Thread.isMainThread ? classify() : DispatchQueue.main.sync { classify() }
  }

  private func applyCursorConfig(_ event: [String: Any]) -> Bool {
    guard let show = event["showHostCursor"] as? Bool else { return false }
    let (changed, activeStream, captureRect, sourceRect, maxW, fpsVal, wid) = withCaptureLock {
      let prev = hostShowsCursor
      hostShowsCursor = show
      return (prev != show, stream, activeCaptureRect, activeSourceRect, streamMaxWidth, streamFps, activeWindowId)
    }
    if changed, let activeStream {
      let cfg = SCStreamConfiguration()
      if let captureRect, let sourceRect, wid != nil {
        let (w, h) = windowTargetSize(windowFrame: captureRect, maxWidth: maxW)
        cfg.width = w
        cfg.height = h
        cfg.sourceRect = sourceRect
        cfg.destinationRect = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
        cfg.scalesToFit = false
      } else if let display = withCaptureLock({ lastDisplay }) {
        let (w, h) = targetSize(display: display, maxWidth: maxW)
        cfg.width = w
        cfg.height = h
        cfg.scalesToFit = true
      }
      cfg.showsCursor = show
      cfg.shouldBeOpaque = true
      if #available(macOS 14.0, *) { cfg.ignoreShadowsSingleWindow = true }
      cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
      cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(15, min(60, fpsVal))))
      cfg.queueDepth = 5
      cfg.capturesAudio = false
      Task { try? await activeStream.updateConfiguration(cfg) }
    }
    return true
  }

  private func apply(events: [[String: Any]]) -> [String: Any] {
    guard AXIsProcessTrusted() else {
      return ["ok": false, "code": "accessibility_denied", "error": "Mac 还没有授予辅助功能权限"]
    }
    inputLock.lock()
    defer { inputLock.unlock() }
    if events.count == 1, let event = events.first, event["type"] as? String == "openEditor" {
      let field = MozeAXTarget(expectedPID: withCaptureLock { activeWindowId == nil ? nil : activeWindowPid })
      let automatic = event["auto"] as? Bool == true
      if automatic && point(event).map({ field?.hit($0) == true }) != true {
        return ["ok": true, "applied": 1, "editor": ["mode": "unavailable"]]
      }
      return ["ok": true, "applied": 1, "editor": editor.open(field, automatic: automatic)]
    }
    var applied = 0
    for event in events {
      let type = event["type"] as? String ?? ""
      if event["target"] != nil && type != "edit" && !editor.accepts(event) { continue }
      switch type {
      case "edit":
        guard editor.edit(event) else { return ["ok": true, "applied": applied] }
        applied += 1
      case "mouse":
        if applyMouse(event) { applied += 1 }
      case "scroll":
        if applyScroll(event) { applied += 1 }
      case "text":
        if let text = event["text"] as? String, !text.isEmpty, applyText(text, guarded: event["target"] != nil) { applied += 1 }
      case "paste":
        if let text = event["text"] as? String, !text.isEmpty, applyPaste(text, guarded: event["target"] != nil) { applied += 1 }
      case "key":
        if applyKey(event) { applied += 1 }
      case "cursorConfig":
        if applyCursorConfig(event) { applied += 1 }
      default:
        break
      }
    }
    return ["ok": true, "applied": applied, "accessibility": true, "cursor": currentCursorShape()]
  }

  private func displayBounds() -> CGRect {
    let (displayID, wid, captureRect, fallbackWindowFrame) = withCaptureLock {
      (lastDisplay?.displayID, activeWindowId, activeCaptureRect, activeWindowFrame)
    }
    if wid != nil {
      // Always map clicks to the exact Quartz rect currently streamed so mouse
      // pointers match what is rendered on screen without frame/crop skew.
      if let captureRect, captureRect.width > 10 && captureRect.height > 10 {
        return captureRect
      }
      if let fallbackWindowFrame, fallbackWindowFrame.width > 10 && fallbackWindowFrame.height > 10 {
        return fallbackWindowFrame
      }
      if let wid,
         let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]],
         let boundsDict = list.first?[kCGWindowBounds as String] as? NSDictionary,
         let liveRect = CGRect(dictionaryRepresentation: boundsDict),
         liveRect.width > 10 && liveRect.height > 10 {
        withCaptureLock {
          activeWindowFrame = liveRect
          activeCaptureRect = liveRect
        }
        return liveRect
      }
    }
    return CGDisplayBounds(displayID ?? CGMainDisplayID())
  }

  private func syncActiveWindowRectIfMoved() {
    let (wid, currentCapture, displayFrame, maxW, fpsVal, bitrateVal, activeStream, lastSync) = withCaptureLock {
      (activeWindowId, activeCaptureRect, activeDisplayFrame, streamMaxWidth, streamFps, streamBitrate, stream, lastWindowSyncAt)
    }
    guard let wid, activeStream != nil, Date().timeIntervalSince(lastSync) >= 0.4 else { return }
    withCaptureLock { lastWindowSyncAt = Date() }
    guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]],
          let boundsDict = list.first?[kCGWindowBounds as String] as? NSDictionary,
          let liveRect = CGRect(dictionaryRepresentation: boundsDict),
          liveRect.width > 10 && liveRect.height > 10 else { return }
    let dFrame = displayFrame ?? CGDisplayBounds(lastDisplay?.displayID ?? CGMainDisplayID())
    let inter = liveRect.intersection(dFrame)
    let clipped = (!inter.isNull && inter.width >= 10 && inter.height >= 10) ? inter : liveRect
    if let prev = currentCapture,
       abs(prev.origin.x - clipped.origin.x) <= 2.0,
       abs(prev.origin.y - clipped.origin.y) <= 2.0,
       abs(prev.width - clipped.width) <= 2.0,
       abs(prev.height - clipped.height) <= 2.0 {
      return
    }
    let sizeChanged = currentCapture.map {
      abs($0.width - clipped.width) > 2.0 || abs($0.height - clipped.height) > 2.0
    } ?? true
    if sizeChanged {
      Task { [weak self] in
        await self?.startStreamIfNeeded(maxWidth: maxW, fps: fpsVal, bitrate: bitrateVal, forceRestart: true)
      }
      return
    }
    let sourceRect = CGRect(
      x: clipped.origin.x - dFrame.origin.x,
      y: clipped.origin.y - dFrame.origin.y,
      width: clipped.width,
      height: clipped.height
    )
    let (w, h) = windowTargetSize(windowFrame: clipped, maxWidth: maxW)
    let showCursor = withCaptureLock { hostShowsCursor }
    let cfg = SCStreamConfiguration()
    cfg.width = w
    cfg.height = h
    cfg.showsCursor = showCursor
    cfg.sourceRect = sourceRect
    cfg.destinationRect = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
    cfg.scalesToFit = false
    cfg.shouldBeOpaque = true
    if #available(macOS 14.0, *) { cfg.ignoreShadowsSingleWindow = true }
    cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(15, min(60, fpsVal))))
    cfg.queueDepth = 5
    cfg.capturesAudio = false
    withCaptureLock {
      activeWindowFrame = clipped
      activeCaptureRect = clipped
      activeSourceRect = sourceRect
    }
    Task { try? await activeStream?.updateConfiguration(cfg) }
  }

  private func point(_ event: [String: Any]) -> CGPoint? {
    guard let x = (event["x"] as? NSNumber)?.doubleValue,
          let y = (event["y"] as? NSNumber)?.doubleValue,
          x.isFinite, y.isFinite else { return nil }
    let bounds = displayBounds()
    let normalizedX = min(1, max(0, x))
    let normalizedY = min(1, max(0, y))
    return CGPoint(x: bounds.origin.x + bounds.width * CGFloat(normalizedX),
                   y: bounds.origin.y + bounds.height * CGFloat(normalizedY))
  }

  private func activateApplication(pid: pid_t) {
    guard pid > 0 else { return }
    DispatchQueue.main.async {
      if let app = NSRunningApplication(processIdentifier: pid) {
        if app.isHidden { app.unhide() }
        app.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
      }
    }
    if AXIsProcessTrusted() {
      let appEl = AXUIElementCreateApplication(pid)
      AXUIElementSetAttributeValue(appEl, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
  }

  private func ensureActiveWindowFrontmost(force: Bool = false) {
    let (wid, pid, title) = withCaptureLock { (activeWindowId, activeWindowPid, activeWindowTitle) }
    guard let wid, let pid, pid > 0 else { return }
    if !force {
      let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
      if frontPid == pid {
        // Keep child windows, popovers (e.g. context/like menus), and sheets on top
        // instead of re-raising the main window and dismissing them on click.
        return
      }
    }
    _ = wid
    activateApplication(pid: pid)
    if let ax = axWindow(pid: pid, title: title ?? "") {
      AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
      AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
      AXUIElementSetAttributeValue(ax, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
    }
    usleep(30_000)
  }

  private func applyMouse(_ event: [String: Any]) -> Bool {
    guard let location = point(event) else { return false }
    let action = event["action"] as? String ?? "move"
    let buttonName = event["button"] as? String ?? "left"
    let button: CGMouseButton = buttonName == "right" ? .right : .left
    let clickCount = Int64(max(1, min(3, (event["clickCount"] as? NSNumber)?.intValue ?? 1)))
    if action == "down" || action == "click" || (action == "drag" && !mouseDown) {
      ensureActiveWindowFrontmost()
    }
    let prevLoc = lastMouseLocation
    let dx = prevLoc.map { location.x - $0.x } ?? 0
    let dy = prevLoc.map { location.y - $0.y } ?? 0
    lastMouseLocation = location
    let source = CGEventSource(stateID: .hidSystemState)
    func post(_ type: CGEventType, clickState: Int64? = nil) {
      guard let ev = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: button) else { return }
      if type == .mouseMoved || type == .leftMouseDragged || type == .rightMouseDragged {
        ev.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        ev.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
      }
      if let clickState {
        ev.setIntegerValueField(.mouseEventClickState, value: clickState)
      }
      ev.post(tap: .cghidEventTap)
    }
    switch action {
    case "down":
      post(.mouseMoved)
      usleep(18_000)
      post(button == .right ? .rightMouseDown : .leftMouseDown)
      mouseDown = true
    case "up":
      post(button == .right ? .rightMouseUp : .leftMouseUp)
      mouseDown = false
      syncActiveWindowRectIfMoved()
    case "click":
      post(.mouseMoved)
      let downType: CGEventType = button == .right ? .rightMouseDown : .leftMouseDown
      let upType: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
      for i in 1...clickCount {
        post(downType, clickState: i)
        post(upType, clickState: i)
      }
      mouseDown = false
    case "drag":
      if !mouseDown {
        post(.mouseMoved)
        usleep(18_000)
        post(button == .right ? .rightMouseDown : .leftMouseDown)
        mouseDown = true
      }
      post(button == .right ? .rightMouseDragged : .leftMouseDragged)
      syncActiveWindowRectIfMoved()
    default:
      if mouseDown {
        post(button == .right ? .rightMouseDragged : .leftMouseDragged)
      } else {
        post(.mouseMoved)
      }
    }
    return true
  }

  private func applyScroll(_ event: [String: Any]) -> Bool {
    let dx = (event["dx"] as? NSNumber)?.int32Value ?? 0
    let dy = (event["dy"] as? NSNumber)?.int32Value ?? 0
    guard dx != 0 || dy != 0 else { return false }
    ensureActiveWindowFrontmost()
    let source = CGEventSource(stateID: .hidSystemState)
    let loc = point(event)
    if let loc {
      CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: loc, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    if let wheel = CGEvent(scrollWheelEvent2Source: source,
                           units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) {
      if let loc {
        wheel.location = loc
      }
      wheel.post(tap: .cghidEventTap)
    }
    return true
  }

  private func applyPaste(_ text: String, guarded: Bool) -> Bool {
    if !guarded { ensureActiveWindowFrontmost() }
    let source = CGEventSource(stateID: .hidSystemState)
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false),
          let written = DispatchQueue.main.sync(execute: { paste.stage(text) }) else { return false }
    defer { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [paste] in paste.restore(written) } }
    if guarded && !editor.stillFocused { return false }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    return true
  }

  private func applyText(_ text: String, guarded: Bool) -> Bool {
    if text.utf16.count > 20 { return applyPaste(text, guarded: guarded) }
    if !guarded { ensureActiveWindowFrontmost() }
    let utf16 = Array(text.utf16)
    guard !utf16.isEmpty else { return false }
    let down = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 0, keyDown: true)
    utf16.withUnsafeBufferPointer { buffer in
      down?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
    }
    down?.post(tap: .cghidEventTap)
    let up = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 0, keyDown: false)
    up?.post(tap: .cghidEventTap)
    return true
  }

  private func applyKey(_ event: [String: Any]) -> Bool {
    if event["target"] == nil { ensureActiveWindowFrontmost() }
    guard let name = event["key"] as? String else { return false }
    var flags: CGEventFlags = []
    if let modifiers = event["modifiers"] as? [String] {
      for modifier in modifiers {
        switch modifier.lowercased() {
        case "cmd", "command", "meta": flags.insert(.maskCommand)
        case "shift": flags.insert(.maskShift)
        case "ctrl", "control": flags.insert(.maskControl)
        case "alt", "option": flags.insert(.maskAlternate)
        default: break
        }
      }
    }
    if name == "cmd" || name == "command" || name == "meta" {
      CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 55, keyDown: true)?.post(tap: .cghidEventTap)
      CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 55, keyDown: false)?.post(tap: .cghidEventTap)
      return true
    }
    guard let code = Self.keyCodes[name.lowercased()] else { return false }
    let source = CGEventSource(stateID: .hidSystemState)
    if let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) {
      down.flags = flags
      down.post(tap: .cghidEventTap)
    }
    if let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) {
      up.flags = flags
      up.post(tap: .cghidEventTap)
    }
    return true
  }

  private static let keyCodes: [String: CGKeyCode] = [
    "return": 36, "enter": 36, "tab": 48, "space": 49, "escape": 53, "esc": 53,
    "backspace": 51, "delete": 117, "forwarddelete": 117,
    "left": 123, "right": 124, "down": 125, "up": 126,
    "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
    "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    // Character keys, for shortcuts such as Cmd+S and for typing through the
    // phone's software keyboard when unicode text is not accepted by an app.
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
    "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16,
    "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
    "equal": 24, "9": 25, "7": 26, "minus": 27, "8": 28, "0": 29,
    "rightbracket": 30, "o": 31, "u": 32, "leftbracket": 33, "i": 34, "p": 35,
    "l": 37, "j": 38, "quote": 39, "k": 40, "semicolon": 41, "backslash": 42,
    "comma": 43, "slash": 44, "n": 45, "m": 46, "period": 47, "grave": 50,
  ]

  /// Runs one shell command for the paired phone's assistant. Output is capped;
  /// the process runs as this user, without sudo.
  private func runCommand(_ command: String, seconds: Int) async -> [String: Any] {
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("moze-exec-\(UUID().uuidString).log")
    FileManager.default.createFile(atPath: temporary.path, contents: nil)
    guard let handle = try? FileHandle(forWritingTo: temporary) else {
      return ["status": "failed", "isError": true, "exitCode": -1, "stopped": false, "output": "could not create command log"]
    }
    defer { try? FileManager.default.removeItem(at: temporary) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    process.environment = environment
    process.standardOutput = handle
    process.standardError = handle
    do {
      try process.run()
    } catch {
      try? handle.close()
      return ["status": "failed", "isError": true, "exitCode": -1, "stopped": false, "output": error.localizedDescription]
    }
    let deadline = Date().addingTimeInterval(Double(seconds))
    while process.isRunning && Date() < deadline {
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    var stopped = false
    if process.isRunning {
      stopped = true
      process.terminate()
      for _ in 0..<20 where process.isRunning {
        try? await Task.sleep(nanoseconds: 100_000_000)
      }
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
    process.waitUntilExit()
    try? handle.close()
    let data = (try? Data(contentsOf: temporary)) ?? Data()
    let capped = data.prefix(256 * 1024)
    var output = String(data: capped, encoding: .utf8) ?? String(decoding: capped, as: UTF8.self)
    if data.count > capped.count {
      output += "\n... output truncated at 256 KB"
    }
    let code = Int(process.terminationStatus)
    let status = stopped ? "timed_out" : (code == 0 ? "success" : "failed")
    return [
      "status": status,
      "isError": status != "success",
      "exitCode": code,
      "output": output,
      "stopped": stopped,
    ]
  }

  private func replyJSON(_ client: Int32, status: Int, _ body: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data("{}".utf8)
    var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
    head += "Content-Type: application/json; charset=utf-8\r\n"
    head += "Content-Length: \(data.count)\r\n"
    head += "Cache-Control: no-store\r\n"
    head += "Connection: close\r\n\r\n"
    sendAll(client, Data(head.utf8) + data)
  }

  private func replyFrame(_ client: Int32, frame: JPEGFrame) {
    let (jpeg, width, height, sequence, _) = frame
    var head = "HTTP/1.1 200 OK\r\n"
    head += "Content-Type: image/jpeg\r\n"
    head += "Content-Length: \(jpeg.count)\r\n"
    head += "Cache-Control: no-store\r\n"
    head += "X-Frame-Width: \(width)\r\n"
    head += "X-Frame-Height: \(height)\r\n"
    head += "X-Frame-Age-Ms: \(frameAgeMs(frame))\r\n"
    head += "X-Frame-Seq: \(sequence)\r\n"
    head += "Connection: close\r\n\r\n"
    sendAll(client, Data(head.utf8) + jpeg)
  }

  @discardableResult
  private func sendAll(_ client: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return false }
      var offset = 0
      while offset < data.count {
        let sent = write(client, base.advanced(by: offset), data.count - offset)
        if sent <= 0 { return false }
        offset += sent
      }
      return true
    }
  }

  private static func reason(_ status: Int) -> String {
    switch status {
    case 200: return "OK"
    case 400: return "Bad Request"
    case 401: return "Unauthorized"
    case 404: return "Not Found"
    case 413: return "Payload Too Large"
    case 503: return "Service Unavailable"
    default: return "Error"
    }
  }
}

// BEGIN MOZE 404 NATIVE CHAT DROP
extension MozeFrontendBridge {
  // Only a validated AppKit drop can mint this private temporary snapshot.
  func attachConfirmedChatFile(_ snapshot: ConfirmedChatDropFile) throws -> [String: Any] {
    try upload(url: snapshot.url)
  }
}
// END MOZE 404 NATIVE CHAT DROP
