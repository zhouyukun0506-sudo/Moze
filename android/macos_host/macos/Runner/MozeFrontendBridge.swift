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
import UserNotifications
import WebKit
import EventKit
import Speech
import AVFoundation
import Vision
import CoreAudio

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
    case coded(code: String, message: String)
  }

  static let shared = MozeFrontendBridge()
  private lazy var localPort: UInt16 = isCommunityByo ? 18_899 : 18_889
  private var baseURL: URL { URL(string: "http://127.0.0.1:\(localPort)")! }
  private var server: Process?
  private var companionProcess: Process?
  private lazy var companionPort: UInt16 = isCommunityByo ? 19_020 : 19_010
  private lazy var controlPort: UInt16 = isCommunityByo ? 19_021 : 19_011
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
  private var hostOwnerToken: String?
  private var serverStarting = false
  private var companionStarting = false
  private let desktopLock = NSLock()
  private var rustdeskIDCache: (id: String?, readAt: Date)?
  private var desktopServer: MozeDesktopServer?
  private weak var mainFrontendChannel: FlutterMethodChannel?
  private let macLaunchLock = NSLock()
  private var pendingMacLaunchEvent: [String: Any]?
  private var consumedMacLaunchIds: [String] = []
  private var macReminderTimers: [String: DispatchSourceTimer] = [:]
  private lazy var handoffReceipts: MozeHandoffReceiptStore = {
    let base = (try? supportDirectory()) ?? FileManager.default.temporaryDirectory
    return MozeHandoffReceiptStore(fileURL: base.appendingPathComponent("handoff/upload-receipts.json"))
  }()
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
    return running || MozeDefaults.shared.bool(forKey: "moze.phoneAccess.enabled")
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
    let next = !(currentlyRunning || MozeDefaults.shared.bool(forKey: "moze.phoneAccess.enabled"))
    MozeDefaults.shared.set(next, forKey: "moze.phoneAccess.enabled")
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
    if let child {
      MozeInstanceRuntime.shared.children?.remove(pid: child.processIdentifier)
      if child.isRunning { child.terminate() }
    }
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
      // Only the Flutter view needs to reveal the sidebar effect below it.
      window.mozeInstallSolidChrome()
      controller.backgroundColor = .clear
      self.appearanceBackdrop = backdrop
    }
  }

  /// Keep AppKit's titlebar and native sidebar material on the same light/dark
  /// appearance as the Flutter shell, so a light page never sits under a dark
  /// translucent window chrome or a mismatched system vibrancy.
  private func updateWindowAppearance(_ controller: FlutterViewController?, mode: String) {
    guard let controller else { return }
    let apply = {
      let window = controller.view.window
      switch mode {
      case "light":
        window?.appearance = NSAppearance(named: .aqua)
      case "dark", "amoled":
        window?.appearance = NSAppearance(named: .darkAqua)
      default:
        window?.appearance = nil
      }
    }
    if Thread.isMainThread {
      apply()
    } else {
      DispatchQueue.main.async(execute: apply)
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
      let prefs = MozeDefaults.shared
      if prefs.object(forKey: "moze.welcome.pending") == nil,
         ProcessInfo.processInfo.environment["MOZE_QA_ISOLATED"] != "1",
         let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
        let dirName = isCommunityByo ? "MozeCommunityMac" : "MozeMac"
        let existing = FileManager.default.fileExists(atPath: support.appendingPathComponent(dirName).path)
        prefs.set(!existing, forKey: "moze.welcome.pending")
      }
      controller.registrar(forPlugin: "MozeAppFramePlugin")
        .register(MozeAppFrameFactory(), withId: "moze/app-frame")
    }
    let channel = FlutterMethodChannel(name: "com.openmausbot.android/frontend", binaryMessenger: controller.engine.binaryMessenger)
    if !detached {
      self.mainFrontendChannel = channel
    }
    channel.setMethodCallHandler { [weak self, weak controller] call, result in
        guard let self else { result(FlutterError(code: "bridge_closed", message: nil, details: nil)); return }
        let args = call.arguments as? [String: Any] ?? [:]
        if detached && scope?.allows(call.method, args: args) != true {
          result(FlutterError(code: "detached_scope", message: "Unavailable in this window", details: nil))
          return
        }
        // Local display preferences must also work before the server is ready.
        // Keep these after the detached-window allowlist and on AppKit's thread.
        if call.method == "getLanguage" {
          result(MozeDefaults.shared.string(forKey: "moze.language") ?? "system")
          return
        }
        if call.method == "getLaunchTarget" && !detached {
          result(self.currentMacLaunchTarget())
          return
        }
        if call.method == "completeWelcome" && !detached {
          MozeDefaults.shared.set(false, forKey: "moze.welcome.pending")
          result(true)
          return
        }
        if call.method == "getAppearance" {
          let mode = MozeDefaults.shared.string(forKey: "moze.appearance") ?? "dark"
          var response: [String: Any] = ["mode": mode, "dark": mode != "light", "amoled": mode == "amoled"]
          let custom = MozeDefaults.shared.string(forKey: "moze.appearance.custom")
          let record = Self.appearanceRecord(custom)
          if record != nil { response["custom"] = custom }
          if let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
            let r = Int((accent.redComponent * 255).rounded())
            let g = Int((accent.greenComponent * 255).rounded())
            let b = Int((accent.blueComponent * 255).rounded())
            response["accent"] = 0xff000000 | (r << 16) | (g << 8) | b
          }
          if !detached {
            self.updateWindowAppearance(controller, mode: mode)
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
            MozeDefaults.shared.set(mode, forKey: "moze.appearance")
            self.updateWindowAppearance(controller, mode: mode)
            result(true)
          } else if let custom = args["custom"] as? String, args["mode"] == nil,
                    let record = Self.appearanceRecord(custom) {
            MozeDefaults.shared.set(custom, forKey: "moze.appearance.custom")
            self.updateAppearanceBackdrop(controller, enabled: record["sidebarBlur"] as? Bool == true)
            result(true)
          } else { result(false) }
          return
        }
        if call.method.hasPrefix("v070") && !detached {
          if MozeV070Host.shared.handlesAsync(call.method) {
            MozeV070Host.shared.handleAsync(call.method, args: args, result: result)
            return
          }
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
          } catch BridgeError.coded(let code, let message) {
            DispatchQueue.main.async { result(FlutterError(code: code, message: message, details: nil)) }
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
      FlutterEventChannel(name: "com.openmausbot.android/frontend/v070-events", binaryMessenger: controller.engine.binaryMessenger)
        .setStreamHandler(MozeV070Host.shared)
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
    let qaMode = MozeInstanceScope.isQaIsolated()
    let phoneAccess = MozeDefaults.shared.bool(forKey: "moze.phoneAccess.enabled")
      || (!qaMode && ProcessInfo.processInfo.environment["MOZE_PHONE_ACCESS"] == "1")
      || hasPairedDevices()
    if phoneAccess {
      MozeDefaults.shared.set(true, forKey: "moze.phoneAccess.enabled")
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
    let token = (MozeInstanceScope.isQaIsolated() ? nil :
      ProcessInfo.processInfo.environment["MOZE_DESKTOP_TOKEN"]) ?? generated
    desktopPort = chooseLoopbackPort(startingAt: 19_030)
    let server = MozeDesktopServer(port: desktopPort, token: token, handoffStore: handoffReceipts)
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
    do {
      let path = try MozeInstanceScope.dataDirectory(environment: ProcessInfo.processInfo.environment)
      return URL(fileURLWithPath: path, isDirectory: true)
    } catch {
      throw Self.error(error.localizedDescription)
    }
  }

  /// A crashed run can leave its recorded server/Companion sidecars alive.
  /// Only the primary instance, and only children whose pid + start time +
  /// executable path + data directory still match this data folder's own
  /// registry, are terminated. Nothing is matched or killed by process name.
  private func cleanupOrphanServers() {
    guard MozeInstanceRuntime.shared.isPrimary,
          let registry = MozeInstanceRuntime.shared.children,
          let root = try? supportDirectory() else { return }
    let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/moze-node").path
    let result = registry.cleanupOrphans(expectedExecutable: executable, expectedDataDirectory: root.path)
    if !result.terminated.isEmpty || !result.skipped.isEmpty {
      NSLog("[MozeMac] owned orphan cleanup terminated=%d skipped=%d",
            result.terminated.count, result.skipped.count)
    }
    guard !result.terminated.isEmpty else { return }
    for _ in 0..<20 {
      if isPortAvailable(18_889) && isPortAvailable(19_010) { break }
      Thread.sleep(forTimeInterval: 0.1)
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
      var hostBytes = [UInt8](repeating: 0, count: 32)
      guard SecRandomCopyBytes(kSecRandomDefault, hostBytes.count, &hostBytes) == errSecSuccess else {
        NSLog("[MozeMac] failed to generate host owner token")
        serverStarting = false
        return
      }
      let ownerToken = Data(hostBytes).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
      let inheritedEnv = ProcessInfo.processInfo.environment
      let qa = MozeInstanceScope.isQaIsolated(environment: inheritedEnv)
      var serverExtras = [
        "OMB_DATA_DIR": data.path,
        "OMB_PORT": String(localPort), "OMB_WEBHOOK_PORT": String(localPort + 1), "OMB_HOST": "127.0.0.1",
        "OMB_HOST_OWNER_STDIN": "1",
        "OMB_DISABLE_TELEMETRY": "1", "OMB_MOZE_BOARD": "1", "OMB_APP_VERSION": runtimeVersion,
        "MOZE_RUNTIME_PROFILE": isCommunityByo ? "community-byo" : "daily"
      ]
      if !qa {
        serverExtras["OMB_VAULT_REQUIRE_MASTER_KEY"] = "1"
        if let vaultKey = readOrCreateVaultKeyHex(dataDir: data, isCommunity: isCommunityByo) {
          serverExtras["OMB_VAULT_KEY_HEX"] = vaultKey
        }
      }
      let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
      let hasBundledHelper = FileManager.default.isExecutableFile(atPath: helpers.appendingPathComponent("opencode").path)
      var extras = serverExtras
      if hasBundledHelper { extras["OPENCODE_DISABLE_AUTOUPDATE"] = "1" }
      // QA never inherits host PATH/HOME; it gets a QA-local PATH and empty
      // qa-bin, so stale or poisoned host tools cannot be discovered.
      guard let childEnv = MozeChildEnvironment.make(
        environment: inheritedEnv, root: root.path, extras: extras,
        helperPath: hasBundledHelper ? helpers.path : nil,
        qaBin: qa ? root.appendingPathComponent("qa-bin", isDirectory: true).path : nil
      ) else {
        NSLog("[MozeMac] embedded service refused invalid QA environment")
        serverStarting = false
        return
      }
      let inputPipe = Pipe()
      child.environment = childEnv
      child.standardInput = inputPipe
      child.standardOutput = FileHandle.nullDevice
      child.standardError = FileHandle.nullDevice
      child.terminationHandler = { process in
        NSLog("[MozeMac] embedded service exited reason=%d status=%d", process.terminationReason.rawValue, process.terminationStatus)
        MozeInstanceRuntime.shared.children?.remove(pid: process.processIdentifier)
        self.serverLock.lock()
        if self.server?.processIdentifier == process.processIdentifier {
          self.server = nil
          self.serverStarting = false
          self.hostOwnerToken = nil
        }
        self.serverLock.unlock()
      }
      serverStarting = true
      try child.run()
      try? inputPipe.fileHandleForWriting.write(contentsOf: Data((ownerToken + "\n").utf8))
      try? inputPipe.fileHandleForWriting.close()
      hostOwnerToken = ownerToken
      server = child; serverStarting = false
      MozeInstanceRuntime.shared.children?.record(pid: child.processIdentifier, role: "server", expectedExecutable: executable)
    } catch {
      NSLog("[MozeMac] embedded service launch failed: %@", error.localizedDescription)
      serverStarting = false
    }
  }

  private func readOrCreateVaultKeyHex(dataDir: URL, isCommunity: Bool) -> String? {
    let service = isCommunity ? "app.moze.community.vault.key" : "app.moze.vault.key"
    let account = "master-key-hex"
    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
    ]
    var readQuery = baseQuery
    readQuery[kSecReturnData as String] = true
    readQuery[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let readStatus = SecItemCopyMatching(readQuery as CFDictionary, &result)
    if readStatus == errSecSuccess,
       let data = result as? Data,
       let existing = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
       existing.count == 64,
       existing.allSatisfy({ $0.isHexDigit }) {
      return existing
    }
    guard readStatus == errSecItemNotFound else { return nil }
    // Import any existing legacy logins-key file without deleting or modifying it.
    var candidateHex: String?
    let legacyURL = dataDir.appendingPathComponent("logins-key")
    if let legacyRaw = try? String(contentsOf: legacyURL, encoding: .utf8) {
      let trimmed = legacyRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if trimmed.count == 64, trimmed.allSatisfy({ $0.isHexDigit }) {
        candidateHex = trimmed
      }
    }
    if candidateHex == nil {
      var bytes = [UInt8](repeating: 0, count: 32)
      guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
      candidateHex = bytes.map { String(format: "%02x", $0) }.joined()
    }
    guard let hex = candidateHex, let data = hex.data(using: .utf8) else { return nil }
    var addQuery = baseQuery
    addQuery[kSecValueData as String] = data
    addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    if addStatus == errSecSuccess { return hex }
    if addStatus == errSecDuplicateItem {
      var retryResult: CFTypeRef?
      if SecItemCopyMatching(readQuery as CFDictionary, &retryResult) == errSecSuccess,
         let retryData = retryResult as? Data,
         let retryHex = String(data: retryData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
         retryHex.count == 64, retryHex.allSatisfy({ $0.isHexDigit }) {
        return retryHex
      }
    }
    return nil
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
    MozeLoopbackPort.choose(startingAt: preferred) { self.isPortAvailable($0) }
  }

  private func startPhoneCompanion() throws {
    companionLock.lock()
    if companionProcess?.isRunning == true { companionLock.unlock(); return }
    guard !companionStarting else { companionLock.unlock(); throw Self.error("手机连接服务正在启动，请稍后刷新") }
    companionStarting = true
    companionLock.unlock()
    defer { companionLock.lock(); companionStarting = false; companionLock.unlock() }

    try ready()
    companionPort = chooseLoopbackPort(startingAt: isCommunityByo ? 19_020 : 19_010)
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
    let inheritedEnv = ProcessInfo.processInfo.environment
    let qa = MozeInstanceScope.isQaIsolated(environment: inheritedEnv)
    guard let companionChildEnv = MozeChildEnvironment.make(
      environment: inheritedEnv, root: root.path, extras: companionEnv,
      helperPath: nil,
      qaBin: qa ? root.appendingPathComponent("qa-bin", isDirectory: true).path : nil
    ) else {
      throw Self.error("隔离验收环境无效，已停止启动 Companion 服务")
    }
    child.environment = companionChildEnv
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    child.terminationHandler = { [weak self] process in
      guard let self else { return }
      MozeInstanceRuntime.shared.children?.remove(pid: process.processIdentifier)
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
      let nodeExecutable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/moze-node").path
      MozeInstanceRuntime.shared.children?.record(pid: child.processIdentifier, role: "companion", expectedExecutable: nodeExecutable)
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

  private func stopPhoneCompanion() {
    companionLock.lock()
    let child = companionProcess
    companionProcess = nil
    companionControlToken = nil
    cachedCompanionAddress = nil
    pairingTokenByOfferID.removeAll()
    companionLock.unlock()
    if let child {
      MozeInstanceRuntime.shared.children?.remove(pid: child.processIdentifier)
      if child.isRunning {
        child.terminate()
        child.waitUntilExit()
      }
    }
  }

  private func rustdeskAppURL() -> URL? {
    if MozeInstanceScope.isQaIsolated() { return nil }
    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.carriez.rustdesk") { return app }
    let fallback = URL(fileURLWithPath: "/Applications/RustDesk.app")
    return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
  }

  private func rustdeskExecutableURL() -> URL? {
    if MozeInstanceScope.isQaIsolated() { return nil }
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
      MozeDefaults.shared.removeObject(forKey: key)
    } else {
      let caption = Self.pairedPhoneCaption(args["name"] as? String ?? "")
      guard !caption.isEmpty, caption.utf16.count <= 60 else {
        throw Self.error("请输入 1 到 60 个字符的手机名称")
      }
      MozeDefaults.shared.set(caption, forKey: key)
      guard MozeDefaults.shared.string(forKey: key) == caption else {
        throw Self.error("手机名称保存失败")
      }
    }
    return ["ok": true, "id": id]
  }

  private func phoneAccessState(pairingOnly: Bool = false) throws -> [String: Any] {
    if !pairingOnly { writeDesktopInfo() }
    companionLock.lock(); let running = companionProcess?.isRunning == true; companionLock.unlock()
    guard running else {
      return ["supported": true, "enabled": false, "ready": false, "transport": "disabled",
              "protocol": "disabled", "listening": false, "tls": false, "tlsRequired": true,
              "tlsError": NSNull(), "tlsIdentityChanged": false,
              "tlsFingerprint": NSNull(), "address": NSNull(),
              "pairedPhones": [[String: Any]](),
              "desktop": pairingOnly ? [:] : hostDesktopState()]
    }
    let state = try companionControlRequest("GET", "/state")
    let port = (state["port"] as? NSNumber)?.intValue ?? Int(companionPort)
    // Report what the companion is actually doing: HTTPS only when the TLS
    // listener is bound, disabled with its error when TLS could not start, and
    // a pending identity-change notice until the owner verifies or re-pairs.
    let protocolValue = (state["protocol"] as? String) ?? ((state["tls"] as? Bool) == true ? "https" : "http")
    let listening = (state["listening"] as? Bool) ?? (state["lan"] is String && protocolValue != "disabled")
    let tlsRequired = (state["tlsRequired"] as? Bool) == true
    let tlsError = state["tlsError"] as? String
    let tlsIdentityChanged = state["tlsIdentityChanged"] as? Bool == true
    let tlsFingerprint = state["tlsFingerprint"] as? String
    let tls = listening && (protocolValue == "https" || (state["tls"] as? Bool) == true)
    let lan = listening ? state["lan"] as? String : nil
    // A locked phone keeps its delegated channel, not necessarily its UI SSE.
    // Never infer liveness from lastSeenAt or a cached conversation index.
    var connected = Set(state["connectedDeviceIds"] as? [String] ?? [])
    if tls {
      connected.formUnion(state["delegatedPhoneIds"] as? [String] ?? [])
    }
    let devicesUnreadable = state["devicesUnreadable"] as? Bool == true ||
      !(state["devices"] is [[String: Any]])
    let phoneRows: [[String: Any]] = (devicesUnreadable ? [] :
      state["devices"] as? [[String: Any]] ?? []).compactMap { row in
      guard let id = row["id"] as? String, Self.validPhoneWorkspaceID(id) else { return nil }
      let model = Self.pairedPhoneCaption(row["name"] as? String ?? "Phone")
      let alias = MozeDefaults.shared.string(forKey: "moze.paired-phone.alias." + id)
      let capabilitiesVersion = (row["capabilitiesVersion"] as? NSNumber)?.intValue ?? 0
      let confirmed = (row["capabilitiesConfirmed"] as? Bool) ?? self.fineGrainedCapabilities(version: capabilitiesVersion)
      return ["id": id, "name": alias ?? model, "modelName": model,
              "lastSeenAt": row["lastSeenAt"] as? NSNumber ?? 0,
              "createdAt": row["createdAt"] as? NSNumber ?? 0,
              "pending": row["pending"] as? Bool == true, "connected": connected.contains(id),
              "cloudDesktopAccess": row["cloudDesktopAccess"] as? Bool == true,
              "browserControlAccess": row["browserControlAccess"] as? Bool == true,
              "desktopViewAccess": row["desktopViewAccess"] as? Bool == true,
              "desktopControlAccess": row["desktopControlAccess"] as? Bool == true,
              "desktopFileAccess": row["desktopFileAccess"] as? Bool == true,
              "desktopExecAccess": row["desktopExecAccess"] as? Bool == true,
              "continuationHandoffAccess": row["continuationHandoffAccess"] as? Bool == true,
              "capabilitiesVersion": capabilitiesVersion,
              "capabilitiesConfirmed": confirmed]
    }
    let address = lan.map { "\($0):\(port)" }
    companionLock.lock()
    cachedCompanionAddress = address
    companionLock.unlock()
    return [
      "supported": true,
      "enabled": true,
      "ready": listening && address != nil,
      "address": address as Any? ?? NSNull(),
      "protocol": protocolValue,
      "listening": listening,
      "tlsRequired": tlsRequired,
      "tlsError": tlsError as Any? ?? NSNull(),
      "tlsIdentityChanged": tlsIdentityChanged,
      "transport": !listening ? "disabled" : (tls ? "local-wifi-tls" : "local-wifi-unencrypted"),
      "endToEndEncrypted": tls,
      "tls": tls,
      "tlsFingerprint": tlsFingerprint as Any? ?? NSNull(),
      "pairedPhones": phoneRows,
      "pairingProgress": Self.phonePairingProgress(state),
      "devicesUnreadable": devicesUnreadable,
      "desktop": pairingOnly ? [:] : hostDesktopState(),
    ]
  }

  /// Fine-grained desktop grants require the companion's capability protocol 2.
  private func fineGrainedCapabilities(version: Int) -> Bool { version >= 2 }

  /// Changes one per-device grant through the companion control API without
  /// touching the pairing: the phone stays paired and its projects/chats stay.
  private func setPairedPhoneCapability(_ args: [String: Any]) throws -> [String: Any] {
    guard let id = args["id"] as? String, Self.validPhoneWorkspaceID(id),
          let capability = args["capability"] as? String,
          let allowed = args["allowed"] as? Bool else { throw Self.error("权限设置无效") }
    let segments: [String: String] = [
      "viewScreen": "desktop-view",
      "controlInput": "desktop-control",
      "fileTransfer": "desktop-file",
      "cloudDesktop": "cloud-desktop",
      "browserControl": "browser-control",
      "commandExecution": "desktop-exec",
      "continuationHandoff": "continuation-handoff",
    ]
    guard let segment = segments[capability] else { throw Self.error("未知的设备权限") }
    let state = try companionControlRequest("GET", "/state")
    guard state["devicesUnreadable"] as? Bool != true,
          let rows = state["devices"] as? [[String: Any]],
          rows.filter({ ($0["id"] as? String) == id }).count == 1 else {
      throw Self.error("找不到这台手机，请刷新已配对列表")
    }
    let updated = try companionControlRequest(allowed ? "POST" : "DELETE", "/devices/" + id + "/" + segment)
    guard updated["devicesUnreadable"] as? Bool != true,
          let updatedRows = updated["devices"] as? [[String: Any]],
          let row = updatedRows.first(where: { ($0["id"] as? String) == id }) else {
      throw Self.error("未能确认权限修改，请刷新后重试")
    }
    let keys: [String: String] = [
      "viewScreen": "desktopViewAccess",
      "controlInput": "desktopControlAccess",
      "fileTransfer": "desktopFileAccess",
      "cloudDesktop": "cloudDesktopAccess",
      "browserControl": "browserControlAccess",
      "commandExecution": "desktopExecAccess",
      "continuationHandoff": "continuationHandoffAccess",
    ]
    if let key = keys[capability], row[key] as? Bool != allowed {
      throw Self.error("未能确认权限修改，请刷新后重试")
    }
    return ["ok": true, "id": id]
  }

  /// Clears the certificate-change notice only after the owner verified the new
  /// identity and re-paired the phones that pinned the old certificate.
  private func reverifyCompanionTls() throws -> [String: Any] {
    companionLock.lock(); let running = companionProcess?.isRunning == true; companionLock.unlock()
    guard running else { throw Self.error("Mac 手机连接尚未开启") }
    _ = try companionControlRequest("POST", "/tls/reverify")
    return try phoneAccessState()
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
    let serverNow = Int64(Date().timeIntervalSince1970 * 1000)
    let remainingMs = expiresAt > 0 ? max(Int64(0), expiresAt - serverNow) : Int64(0)
    let offer: [String: Any] = [
      "id": id,
      "pairingRef": Self.phonePairingProgress(state)["openRef"] ?? NSNull(),
      "code": code,
      "expiresAt": expiresAt,
      "serverNow": serverNow,
      "remainingMs": remainingMs,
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
    MozeLoopbackPort.isAvailable(port)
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
    if let token {
      req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
    } else {
      serverLock.lock()
      let owner = hostOwnerToken
      serverLock.unlock()
      if let owner {
        req.setValue(owner, forHTTPHeaderField: "x-openmausbot-host-owner")
      }
    }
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
            if method == "pickChatAttachments" {
              let selected = Array(urls.prefix(20))
              let staged = try selected.map {
                try self.stageV070IntakeCopy($0, prefix: "attach")
              }
              do {
                value = try selected.indices.map { index -> [String: Any] in
                  var item = try self.upload(url: selected[index])
                  item["localPath"] = staged[index]["path"]
                  item["sha256"] = staged[index]["sha256"]
                  item["bytes"] = staged[index]["bytes"]
                  return item
                }
              } catch {
                self.emitV070LocalIntake(staged: staged, source: "attachment")
                throw error
              }
            } else if method == "pickBotAvatar" {
              guard let url = urls.first, let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Self.error("无法读取所选图片") }
              let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
              value = ["bytes": bytes, "mime": mime, "name": url.lastPathComponent]
            } else {
              value = try urls.map { try self.upload(url: $0) }
            }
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
      return MozeDefaults.shared.dictionary(forKey: "moze.primary-core.v1") ?? NSNull()
    }
    if method == "setPrimaryCore" {
      guard args["version"] as? Int == 1, let mode = args["mode"] as? String,
          ["phoneFirst", "computerFirst"].contains(mode) else { return false }
      var saved: [String: Any] = ["version": 1, "mode": mode]
      if let peer = args["peerId"], !(peer is NSNull) {
        guard let id = peer as? String, Self.validPhoneWorkspaceID(id) else { return false }
        saved["peerId"] = id
      }
      MozeDefaults.shared.set(saved, forKey: "moze.primary-core.v1")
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
      MozeDefaults.shared.set(args["language"] ?? "system", forKey: "moze.language"); return true
    case "setShowToolCalls": return try request("PUT", "/api/config", body: ["features": ["showToolCalls": args["enabled"] ?? false]])
    case "getPlanUsage":
      let refresh = (args["refresh"] as? Bool ?? false) ? "1" : "0"
      return try request("GET", "/api/plan-usage?refresh=\(refresh)")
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
    case "setPairedPhoneCapability":
      return try setPairedPhoneCapability(args)
    case "reverifyCompanionTls":
      return try reverifyCompanionTls()
    case "setPhoneAccessEnabled":
      let enabled = args["enabled"] as? Bool == true
      MozeDefaults.shared.set(enabled, forKey: "moze.phoneAccess.enabled")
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
    case "getHomeBoardPin": return MozeDefaults.shared.dictionary(forKey: "moze.home.pin") ?? NSNull()
    case "setHomeBoardPin":
      if let pin = args["pin"] as? [String: Any] { MozeDefaults.shared.set(pin, forKey: "moze.home.pin") }
      else { MozeDefaults.shared.removeObject(forKey: "moze.home.pin") }
      return true
    case "getMozeLayoutConfig":
      return MozeDefaults.shared.dictionary(forKey: "moze.layout.record") ?? NSNull()
    case "saveMozeLayoutConfig":
      guard let config = args["config"] as? [String: Any], config["version"] as? Int == 1 else { throw Self.error("布局配置无效") }
      var record = MozeDefaults.shared.dictionary(forKey: "moze.layout.record") ?? [:]
      var history = record["history"] as? [[String: Any]] ?? []
      if let previous = record["config"] as? [String: Any] { history.append(previous); history = Array(history.suffix(20)) }
      record["config"] = config; record["history"] = history
      MozeDefaults.shared.set(record, forKey: "moze.layout.record"); return true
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
    case "loadChatMessages": return try loadChatMessages(args)
    case "verifyChatSend": return verifyChatSend(args)
    case "checkChatAttachments": return checkChatAttachments(args)
    case "verifyHandoffTransfer": return handoffVerifyTransfer(args)
    case "openHandoffFile": return handoffLocalFileAction("open", args)
    case "locateHandoffFile": return handoffLocalFileAction("locate", args)
    case "recoverChatAnswer": return recoverChatAnswer(args)
    case "continueChatAnswer": return continueChatAnswer(args)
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
      var createBody: [String: Any] = [:]
      if let incognito = args["incognito"] as? [String: Any] {
        createBody["incognito"] = incognito
      } else if let incognitoBool = args["incognito"] as? Bool, incognitoBool {
        createBody["incognito"] = [:]
      }
      return try request("POST", "/api/bots/\(key(args["botId"]))/tasks", body: createBody)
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
    case "checkAppUpdates":
      let fresh = args["fresh"] as? Bool ?? true
      let suffix = fresh ? "?fresh=1" : ""
      return try request("GET", "/api/updates/check\(suffix)")
    case "getDiagnosticsPreview": return try diagnosticsPreview()
    case "consumeLaunchTarget":
      return consumeMacLaunchTarget(args["eventId"] as? String)
    case "getAiSettings": return try aiSettings(refresh: args["refresh"] as? Bool == true)
    case "engineSetup": return try engineSetup(args)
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
      MozeDefaults.shared.set(enabled, forKey: "moze.advanced")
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
    case "reconcileWorkspaceFileAction": return try reconcileWorkspaceFileAction(args)
    case "sha256WorkspaceFile": return try sha256WorkspaceFileInfo(args)
    case "mozeStorageOverview": return try mozeStorageOverviewInfo()
    case "mozeClearCache": return try mozeClearAppCache()
    case "createWorkspaceFileText": return try createWorkspaceFileText(args)
    case "renameWorkspaceFile": return try renameWorkspaceFile(args)
    case "deleteWorkspaceFile": return try deleteWorkspaceFile(args)
    case "shareWorkspaceFile": return try shareWorkspaceFile(args)
    case "openFile": return try openWorkspaceFile(args)
    case "readFilePreview": return try readWorkspaceFilePreview(args)
    case "getChatDraft":
      return readChatDraft("moze.chatDraft", args) ?? ""
    case "saveChatDraft":
      MozeDefaults.shared.set(args["text"] as? String ?? "", forKey: chatDraftKey("moze.chatDraft", args))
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
        MozeDefaults.shared.set(raw, forKey: chatDraftKey("moze.chatAttachDraft", args))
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
    case "runRuntimeCoordination":
      var body = args
      let allowed = Set(["coordinate", "coordinateStatus", "coordinateCancel"])
      let rawAction = (args["action"] as? String) ?? ""
      body["action"] = allowed.contains(rawAction) ? rawAction : "coordinate"
      return (try? request("POST", "/api/moze/workbench", body: body)) ?? ["ok": false, "fallback": true]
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
    case "readEditableDocs": return try v060ReadEditableDocs(args["workspace"] as? String ?? "local")
    case "writeEditableDocs": return try v060WriteEditableDocs(args)
    case "exportEditableDocument": return try v060ExportEditableDocument(args)
    case "offerContinuationHandoff": return try v060OfferContinuationHandoff(args)
    case "listContinuationHandoffs": return try v060ListContinuationHandoffs(args)
    case "respondContinuationHandoff": return try v060RespondContinuationHandoff(args)
    case "verifyContinuationHandoff": return try v060VerifyContinuationHandoff(args)
    case "revokeContinuationHandoff": return try v060RevokeContinuationHandoff(args)
    case "getReminderNotificationPermission": return v060ReminderPermissionState()
    case "scheduleFollowUpReminder": return try v060ScheduleReminder(args)
    case "cancelFollowUpReminder": return v060CancelReminder(args["reminderId"] as? String)
    case "syncFollowUpReminders": return try v060SyncReminders(args["items"] as? [[String: Any]] ?? [])
    case "getWorkspaceStorageSummary": return try v060StorageSummary(args["workspace"] as? String ?? "local")
    case "clearAppRebuildableCache": return try v060ClearRebuildableCache()
    case "v070FollowUpMail": return v070FollowUpMail(args)
    case "v070TakePendingShare", "v070AckShare", "v070PickFiles", "v070ContentAnalyze", "v070PickDirectory", "v070WatchSnapshot", "v070WatchOpen", "v070WatchRelease", "v070CalendarStatus", "v070RequestCalendarPermission", "v070ListCalendars", "v070ReadCalendar", "v070WriteCalendarEvent", "v070DelegateList", "v070DelegateFetch", "v070DelegatePrepDoc", "v070DelegateVerify", "v070ComputerCapabilities", "v070FileAction", "v070SpeechPermission", "v070SpeechStart", "v070SpeechStop", "v070Speak", "v070StopSpeaking", "v070SyncReminders", "v070ReminderPermission":
      return try MozeV070Host.shared.handleSync(method, args: args)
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
        var row: [String: Any] = ["threadId": thread["threadId"] ?? "", "botId": bot["id"] ?? "", "botName": bot["name"] ?? "", "title": thread["title"] ?? "", "unread": thread["unread"] ?? false, "busy": thread["busy"] ?? false, "updatedAt": thread["updatedAt"] ?? 0]
        if let origin = thread["origin"] { row["origin"] = origin }
        return row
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
  /// Read-only answer recovery bridge: returns server JSON plus ok/threadId.
  private func recoverChatAnswer(_ args: [String: Any]) -> [String: Any] {
    guard (args["sendWorkspace"] as? String) == "local",
          let thread = args["threadId"] as? String, !thread.isEmpty
    else { return ["ok": false, "unsupported": true, "code": "answer_recovery_unavailable"] }
    let include = args["includeSnapshot"] as? Bool != false
    var parts = ["includeSnapshot=\(include ? "1" : "0")"]
    for name in ["sendId", "messageId", "turnId"] {
      if let value = args[name] as? String, !value.isEmpty { parts.append("\(name)=\(safe(value))") }
    }
    let route = include ? "answer-recovery" : "answer-status"
    do {
      var payload = try request("GET", "/api/threads/\(safe(thread))/\(route)?\(parts.joined(separator: "&"))")
      payload["ok"] = true
      payload["threadId"] = thread
      return payload
    } catch {
      return ["ok": false, "unsupported": true, "code": "answer_recovery_unavailable", "threadId": thread]
    }
  }

  /// Explicit user-confirmed continuation; failures preserve server error fields.
  private func continueChatAnswer(_ args: [String: Any]) -> [String: Any] {
    guard (args["sendWorkspace"] as? String) == "local",
          let thread = args["threadId"] as? String, !thread.isEmpty,
          let continueId = args["continueId"] as? String, (8...120).contains(continueId.count),
          args["confirmCost"] as? Bool == true
    else { return ["ok": false, "code": "confirm_required"] }
    var body: [String: Any] = ["continueId": continueId, "confirmCost": true]
    for name in ["sendId", "messageId", "turnId"] {
      if let value = args[name] as? String, !value.isEmpty { body[name] = value }
    }
    guard let authToken = try? token(),
          let first = try? performRequest("POST", "/api/threads/\(safe(thread))/continue-answer", body: body, token: authToken)
    else { return ["ok": false, "code": "continue_unconfirmed", "threadId": thread] }
    var payload = first.payload
    payload["threadId"] = thread
    if (200..<300).contains(first.status) {
      payload["ok"] = true
      return payload
    }
    payload["ok"] = false
    if [404, 405, 501].contains(first.status), payload["code"] == nil {
      payload["unsupported"] = true
      payload["code"] = "continue_unsupported"
    }
    return payload
  }

  /// Older-history window for search jumps; mirrors the server's around/before
  /// page without changing the initial snapshot path.
  private func loadChatMessages(_ args: [String: Any]) throws -> [String: Any] {
    do {
      let thread = try key(args["threadId"])
      let limit = max(1, min(200, (args["limit"] as? NSNumber)?.intValue ?? 80))
      var query = "limit=\(limit)"
      if let before = args["before"] as? String, !before.isEmpty { query += "&before=\(safe(before))" }
      if let around = args["around"] as? String, !around.isEmpty { query += "&around=\(safe(around))" }
      let page = try request("GET", "/api/threads/\(thread)/messages?\(query)")
      return ["messages": page["messages"] ?? [], "hasMore": page["hasMore"] ?? false,
              "activeLeafId": page["activeLeafId"] ?? NSNull(), "threadId": thread]
    } catch {
      let message = "\(error)"
      let lower = message.lowercased()
      let code: String
      if lower.contains("404") || lower.contains("no such message") || lower.contains("not found") {
        code = "message_not_found"
      } else if lower.contains("401") || lower.contains("403") || lower.contains("permission") || lower.contains("revoked") {
        code = "chat_access_revoked"
      } else {
        code = "chat_load_failed"
      }
      throw Self.error("\(code): \(message)")
    }
  }

  /// Reconciles an unconfirmed send against the server's sendId ledger. Any
  /// failure answers ok:false so the phone keeps it pending instead of resending.
  private func verifyChatSend(_ args: [String: Any]) -> [String: Any] {
    guard (args["sendWorkspace"] as? String) == "local",
          let thread = args["threadId"] as? String, !thread.isEmpty,
          let sendId = args["sendId"] as? String, (16...80).contains(sendId.count),
          let text = args["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return ["ok": false] }
    var body: [String: Any] = ["sendId": sendId, "text": text]
    if let ref = args["replyToId"] as? String, !ref.isEmpty { body["replyToId"] = ref }
    if (args["mode"] as? String) == "goal" { body["mode"] = "goal" }
    guard let response = try? request("POST", "/api/threads/\(safe(thread))/send-status", body: body),
          response["ok"] as? Bool != false,
          let state = response["state"] as? String,
          ["confirmed", "absent", "conflict", "cancelled"].contains(state)
    else { return ["ok": false] }
    return ["ok": true, "threadId": thread, "state": state,
            "messageId": response["messageId"] ?? NSNull(),
            "queued": response["queued"] ?? false]
  }

  /// Checks each draft attachment independently with a one-byte range read.
  private func checkChatAttachments(_ args: [String: Any]) -> [[String: Any]] {
    let attachments = args["attachments"] as? [[String: Any]] ?? []
    var output: [[String: Any]] = []
    for row in attachments {
      guard let id = row["id"] as? String, !id.isEmpty, id.count <= 120 else { continue }
      let path = (row["path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      output.append(["id": id, "state": path.isEmpty ? "missing" : probeAttachment(path)])
    }
    return output
  }

  private func probeAttachment(_ rawPath: String) -> String {
    let path: String
    if rawPath.hasPrefix("/api/") {
      path = rawPath
    } else if rawPath.hasPrefix("attachments/") {
      path = "/api/" + rawPath
    } else if rawPath.hasPrefix("http://") || rawPath.hasPrefix("https://") || rawPath.hasPrefix("content://") {
      return "unreadable"
    } else {
      let expanded = (rawPath as NSString).expandingTildeInPath
      if FileManager.default.fileExists(atPath: expanded) {
        return FileManager.default.isReadableFile(atPath: expanded) ? "ok" : "permission"
      }
      return "missing"
    }
    guard let authToken = try? token() else { return "unreadable" }
    var url = baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    if let q = path.firstIndex(of: "?") {
      let rawPathPart = String(path[..<q]); let query = String(path[path.index(after: q)...])
      url = baseURL.appendingPathComponent(rawPathPart.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
      components?.percentEncodedQuery = query
      url = components?.url ?? url
    }
    var request = URLRequest(url: url, timeoutInterval: 12)
    request.httpMethod = "GET"
    request.setValue("Bearer \(authToken)", forHTTPHeaderField: "authorization")
    request.setValue("bytes=0-0", forHTTPHeaderField: "range")
    guard let (_, http) = try? syncDataTask(request, timeoutSeconds: 15) else { return "unreadable" }
    switch http.statusCode {
    case 200..<300: return "ok"
    case 404, 410: return "missing"
    case 401, 403: return "permission"
    default: return "unreadable"
    }
  }

  /// Redacted allowlist preview: no logs, paths, device names or credentials.
  private func diagnosticsPreview() throws -> [String: Any] {
    let info = Bundle.main.infoDictionary ?? [:]
    let osVer = ProcessInfo.processInfo.operatingSystemVersion
    let health = try? request("GET", "/api/health")
    var preview: [String: Any] = [
      "appVersion": info["CFBundleShortVersionString"] as? String ?? "0.0.0",
      "buildNumber": info["CFBundleVersion"] as? String ?? "0",
      "platform": "macos",
      "osVersion": "macOS \(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)",
      "clientType": "daily",
      "serviceStatus": health == nil ? "not_answering" : "connected",
      "recentErrorCategory": "none",
    ]
    if let version = health?["version"] as? String { preview["serverVersion"] = version }
    if let bundled = info["MozeBuildCommit"] as? String,
       bundled.range(of: "^[0-9a-fA-F]{7,40}$", options: .regularExpression) != nil {
      preview["sourceCommit"] = bundled.lowercased()
    } else if let commit = ProcessInfo.processInfo.environment["MOZE_SOURCE_COMMIT"],
       commit.range(of: "^[0-9a-fA-F]{7,40}$", options: .regularExpression) != nil {
      preview["sourceCommit"] = commit.lowercased()
    }
    return preview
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
    let thread = try key(threadId); let page = try request("GET", "/api/threads/\(thread)/messages?limit=160")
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
    case "fork":
      let group = args["groupId"] as? String ?? ""
      let messageId = (args["messageId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let branchLeafId = (args["branchLeafId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let forkTitle = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let clientRequestId = (args["clientRequestId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      var body: [String: Any] = [:]
      if let messageId, !messageId.isEmpty {
        body["messageId"] = messageId
      } else {
        body["latest"] = true
      }
      if let branchLeafId, !branchLeafId.isEmpty { body["branchLeafId"] = branchLeafId }
      if let forkTitle, !forkTitle.isEmpty { body["title"] = forkTitle }
      if let clientRequestId, !clientRequestId.isEmpty { body["clientRequestId"] = clientRequestId }
      let path = group.isEmpty
        ? "/api/bots/\(try key(args["botId"]))/tasks/\(thread)/forks"
        : "/api/groups/\(try key(group))/tasks/\(thread)/forks"
      let tok = try token()
      let res = try performRequest("POST", path, body: body, token: tok)
      if !(200..<300).contains(res.status) {
        let code = res.payload["code"] as? String ?? ""
        let msg = res.payload["error"] as? String ?? "Could not create branch"
        if messageId != nil && !messageId!.isEmpty &&
            (res.status == 405 || res.status == 501 || (res.status == 400 && code.isEmpty)) {
          throw BridgeError.coded(code: "fork_message_unsupported", message: "This host does not support branching from a specific message.")
        }
        if !code.isEmpty {
          throw BridgeError.coded(code: code, message: msg)
        }
        throw Self.error(msg)
      }
      let createdTask = res.payload["task"] as? [String: Any]
      return [
        "threadId": createdTask?["threadId"] as? String ?? "",
        "deduplicated": res.payload["deduplicated"] as? Bool ?? false,
        "deleted": false,
      ]
    case "incognito":
      let bot = try key(args["botId"])
      let rawIncognito: Any = args["incognito"] ?? NSNull()
      let res = try request("PATCH", "/api/bots/\(bot)/tasks/\(thread)", body: ["incognito": rawIncognito])
      let task = res["task"] as? [String: Any]
      return ["threadId": thread, "incognito": task?["incognito"] ?? NSNull(), "deleted": false]
    case "export": return try request("GET", "/api/threads/\(thread)/export?format=markdown")
    default: throw Self.error("这个会话操作暂不支持")
    }
  }
  private func handoffActiveUploads() -> Set<String> {
    desktopLock.lock()
    let server = desktopServer
    desktopLock.unlock()
    return server?.activeHandoffUploadIds() ?? []
  }

  private func handoffVerifyTransfer(_ args: [String: Any]) -> [String: Any] {
    let direction = args["direction"] as? String ?? ""
    let deviceId = args["deviceId"] as? String ?? ""
    let workspace = args["workspace"] as? String ?? ""
    let name = args["name"] as? String ?? ""
    let transferId = args["transferId"] as? String
    let uploadId = args["uploadId"] as? String
    let size = (args["size"] as? NSNumber)?.int64Value
    let sha = args["sha256"] as? String
    let validMac = deviceId.range(of: "^[A-Za-z0-9_-]{1,80}$", options: .regularExpression) != nil
    let validWs = workspace.range(of: "^(local|mac:[A-Za-z0-9_-]{1,80})$", options: .regularExpression) != nil
    guard direction == "phoneToMac" || direction == "macToPhone" else {
      return ["ok": false, "status": "failed"]
    }
    if direction == "macToPhone" {
      // The file is owned by the paired phone; this Mac has no local copy or
      // direct query channel, so report honestly instead of claiming absence.
      return ["ok": false, "status": "unable_to_verify"]
    }
    guard validMac, validWs, MozeHandoffReceiptStore.safeName(name),
          transferId == nil || MozeHandoffReceiptStore.validTransferId(transferId),
          uploadId == nil || MozeHandoffReceiptStore.validUploadId(uploadId),
          size == nil || (size! >= 0 && size! <= MozeHandoffReceiptStore.maxPhoneToMacBytes),
          sha == nil || MozeHandoffReceiptStore.validSha256(sha) else {
      return ["ok": false, "status": "failed"]
    }
    guard transferId != nil || uploadId != nil else {
      return ["ok": false, "status": "unable_to_verify"]
    }
    let resolution = handoffReceipts.resolve(
      uploadId: uploadId, transferId: transferId, activeUploads: handoffActiveUploads(),
      expectedName: nil, expectedSize: size, expectedSha: sha,
      expectedRequestedName: name.isEmpty ? nil : name)
    let status = handoffReceipts.verifyStatus(resolution)
    if status == "found" {
      var reply: [String: Any] = [
        "ok": true, "status": "found", "found": true,
        "name": resolution.name ?? "", "size": resolution.size ?? 0,
        "sha256": resolution.sha256 ?? "", "folder": "Downloads/Moze",
      ]
      if let uploadId = resolution.uploadId { reply["uploadId"] = uploadId }
      if let transferId = resolution.transferId { reply["transferId"] = transferId }
      if let verifiedAt = resolution.verifiedAt { reply["verifiedAt"] = verifiedAt }
      return reply
    }
    if status == "not_found" || status == "processing" {
      return ["ok": true, "status": status, "found": false]
    }
    if status == "unable_to_verify" {
      return ["ok": false, "status": "unable_to_verify", "found": false]
    }
    return ["ok": false, "status": status, "found": false]
  }

  private func handoffPerformOnMain<T>(_ block: () -> T) -> T {
    if Thread.isMainThread { return block() }
    return DispatchQueue.main.sync(execute: block)
  }

  private func handoffOpenOnMac(_ url: URL) -> String {
    return handoffPerformOnMain {
      guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return "no_app" }
      return NSWorkspace.shared.open(url) ? "opened" : "no_app"
    }
  }

  private func handoffLocalFileAction(_ action: String, _ args: [String: Any]) -> [String: Any] {
    let direction = args["direction"] as? String ?? ""
    let deviceId = args["deviceId"] as? String ?? ""
    let workspace = args["workspace"] as? String ?? ""
    let folder = args["folder"] as? String ?? ""
    let name = args["name"] as? String ?? ""
    let size = (args["size"] as? NSNumber)?.int64Value
    let sha = args["sha256"] as? String
    let transferId = args["transferId"] as? String
    let uploadId = args["uploadId"] as? String
    if direction == "macToPhone" {
      return ["ok": false, "status": "other_device"]
    }
    let validMac = deviceId.range(of: "^[A-Za-z0-9_-]{1,80}$", options: .regularExpression) != nil
    let validWs = workspace.range(of: "^(local|mac:[A-Za-z0-9_-]{1,80})$", options: .regularExpression) != nil
    guard direction == "phoneToMac", validMac, validWs, folder == "Downloads/Moze",
          MozeHandoffReceiptStore.safeName(name),
          size != nil, size! >= 0, size! <= MozeHandoffReceiptStore.maxPhoneToMacBytes,
          sha == nil || MozeHandoffReceiptStore.validSha256(sha),
          transferId == nil || MozeHandoffReceiptStore.validTransferId(transferId),
          uploadId == nil || MozeHandoffReceiptStore.validUploadId(uploadId) else {
      return ["ok": false, "status": "failed"]
    }
    if transferId == nil && uploadId == nil {
      return ["ok": false, "status": "unable_to_verify"]
    }
    let resolution = handoffReceipts.resolve(
      uploadId: uploadId, transferId: transferId, activeUploads: handoffActiveUploads(),
      expectedName: name, expectedSize: size, expectedSha: sha)
    guard resolution.status == "found", let fileURL = resolution.fileURL else {
      let mapped: String
      switch resolution.status {
      case "moved", "replaced", "ambiguous", "missing", "unable_to_verify":
        mapped = resolution.status
      case "not_found":
        mapped = "missing"
      case "processing":
        mapped = "failed"
      default:
        mapped = "failed"
      }
      return ["ok": false, "status": mapped]
    }
    let actionStatus: String
    if action == "locate" {
      handoffPerformOnMain { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
      actionStatus = "located"
    } else {
      actionStatus = handoffOpenOnMac(fileURL)
    }
    if actionStatus == "opened" || actionStatus == "located" {
      var reply: [String: Any] = [
        "ok": true, "status": actionStatus,
        "name": resolution.name ?? name,
        "size": resolution.size ?? size!,
        "sha256": resolution.sha256 ?? sha ?? "",
        "folder": "Downloads/Moze",
      ]
      if let uploadId = resolution.uploadId { reply["uploadId"] = uploadId }
      if let transferId = resolution.transferId { reply["transferId"] = transferId }
      return reply
    }
    return ["ok": false, "status": actionStatus]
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
      let downloads = MozeInstanceScope.isQaIsolated()
        ? MozeInstanceScope.downloadsDirectory().deletingLastPathComponent()
        : (try FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? supportDirectory().appendingPathComponent("exports", isDirectory: true))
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
        if let cursor = MozeDefaults.shared.string(forKey: "moze.events.cursor"), !cursor.isEmpty { query.append(URLQueryItem(name: "since", value: cursor)) }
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
      if let cursor = event["cursor"] as? String { MozeDefaults.shared.set(cursor, forKey: "moze.events.cursor") }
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

  private static let buildHashLock = NSLock()
  private static var buildHashCache: [String: String] = [:]

  private func cachedFileSha256(_ key: String, _ url: URL?) -> String? {
    guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
    Self.buildHashLock.lock()
    let hit = Self.buildHashCache[key]
    Self.buildHashLock.unlock()
    if let hit { return hit }
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = (try? handle.read(upToCount: 256 * 1024)) ?? nil
      if let chunk, !chunk.isEmpty { hasher.update(data: chunk) } else { break }
    }
    let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    Self.buildHashLock.lock()
    Self.buildHashCache[key] = digest
    Self.buildHashLock.unlock()
    return digest
  }

  private func aboutInfo() throws -> [String: Any] {
    let info = Bundle.main.infoDictionary ?? [:]
    let health = try? request("GET", "/api/health")
    let osVer = ProcessInfo.processInfo.operatingSystemVersion
    let bundleId = Bundle.main.bundleIdentifier ?? "app.moze.macos"
    let appBin = Bundle.main.privateFrameworksURL?
      .appendingPathComponent("App.framework/Versions/A/App")
      ?? Bundle.main.executableURL
    let runtimeJs = Bundle.main.resourceURL?
      .appendingPathComponent("server/index.js")
    return [
      "appVersion": info["CFBundleShortVersionString"] as? String ?? "0.1.198",
      "versionCode": Int(info["CFBundleVersion"] as? String ?? "1") ?? 1,
      "packageName": Bundle.main.bundleIdentifier ?? "app.moze.macos",
      "channel": bundleId,
      "sourceCommit": (info["MozeBuildCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "",
      "binarySha256": cachedFileSha256("mac-binary-\(appBin?.path ?? "none")", appBin) ?? NSNull(),
      "runtimeEntrySha256": cachedFileSha256("mac-runtime-\(runtimeJs?.path ?? "none")", runtimeJs) ?? NSNull(),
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

  private func engineSetupComponent(_ raw: String) -> String {
    raw.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
  }

  private func engineSetupHttp(_ method: String, _ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 50) throws -> [String: Any] {
    let cleanBase = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard let url = URL(string: "\(cleanBase)\(path.hasPrefix("/") ? path : "/\(path)")") else {
      throw Self.error("本地服务地址无效")
    }
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.httpMethod = method
    req.setValue("application/json", forHTTPHeaderField: "accept")
    if let body {
      req.httpBody = try JSONSerialization.data(withJSONObject: body)
      req.setValue("application/json", forHTTPHeaderField: "content-type")
    }
    req.setValue("Bearer \(try token())", forHTTPHeaderField: "authorization")
    let (data, http) = try syncDataTask(req, timeoutSeconds: timeout + 5)
    let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    guard (200..<300).contains(http.statusCode) else {
      throw Self.error(payload["error"] as? String ?? "请求失败 (HTTP \(http.statusCode))")
    }
    return payload
  }

  private func mapProviderAuthFlow(_ root: [String: Any]) -> [String: Any] {
    let auth = root["auth"] as? [String: Any] ?? root
    return [
      "phase": auth["phase"] ?? "waiting",
      "flowId": auth["flowId"] ?? NSNull(),
      "code": auth["userCode"] ?? NSNull(),
      "url": auth["authorizationUrl"] ?? NSNull(),
      "reason": auth["reason"] ?? NSNull(),
      "expiresAt": auth["expiresAt"] ?? NSNull(),
    ]
  }

  private func engineSetup(_ args: [String: Any]) throws -> [String: Any] {
    let id = args["instanceId"] as? String ?? ""
    let action = args["action"] as? String ?? ""
    guard !id.isEmpty else { throw Self.error("缺少服务商标识") }
    let base = "/api/instances/\(engineSetupComponent(id))"
    let flowId = args["flowId"] as? String ?? ""
    switch action {
    case "start":
      return mapProviderAuthFlow(try engineSetupHttp("POST", "\(base)/auth/start", body: [:], timeout: 95))
    case "status":
      return mapProviderAuthFlow(try engineSetupHttp("GET", "\(base)/auth/status?flowId=\(engineSetupComponent(flowId))"))
    case "complete":
      _ = try engineSetupHttp("POST", "\(base)/auth/complete", body: ["flowId": flowId, "code": args["code"] as? String ?? ""], timeout: 95)
      return ["phase": "succeeded", "flowId": flowId]
    case "cancel":
      _ = try engineSetupHttp("POST", "\(base)/auth/cancel", body: ["flowId": flowId])
      return ["ok": true]
    case "signOut":
      _ = try engineSetupHttp("POST", "\(base)/auth/sign-out", body: [:])
      return ["ok": true]
    case "install":
      _ = try engineSetupHttp("POST", "\(base)/install", body: [:], timeout: 240)
      return ["ok": true]
    case "probe":
      let cli = (args["cli"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !cli.isEmpty, !cli.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
        return ["ok": false]
      }
      let probe = try engineSetupHttp("POST", "/api/cli-test", body: ["cli": cli, "driver": args["driver"] as? String ?? ""], timeout: 65)
      guard probe["ok"] as? Bool == true else { return ["ok": false] }
      _ = try engineSetupHttp("PATCH", base, body: ["cli": cli])
      return ["ok": true]
    default:
      throw Self.error("不支持的服务商操作")
    }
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
      let installInfo = entry["install"] as? [String: Any] ?? [:]
      let installCommands = installInfo["command"] as? [String: String] ?? [:]
      let installText = installCommands["darwin"] ?? installCommands["linux"] ?? installInfo["command"] as? String ?? ""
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
        "localSetup": true,
        "cli": entry["cli"] ?? NSNull(),
        "cliDefault": entry["cliDefault"] ?? NSNull(),
        "cliCandidates": entry["cliCandidates"] ?? [],
        "reason": snapshot["reason"] ?? NSNull(),
        "install": installText,
        "installMap": installCommands,
        "installServerAvailable": installInfo["server"] is [String: Any],
        "npmPackage": installInfo["npmPackage"] ?? NSNull(),
        "signInCommand": installInfo["signInCommand"] ?? NSNull(),
        "docsUrl": installInfo["docsUrl"] ?? NSNull(),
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
    let advanced = MozeDefaults.shared.bool(forKey: "moze.advanced")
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
            "fileOps": ["copy", "move", "trash", "restore", "actionLedger"], "fileActionProtocol": 1, "trashedFiles": trashed,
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
    let actionId: String?
    do {
      actionId = try MozeFileActionLedger.actionId(args["actionId"])
    } catch let failure as MozeFileActionLedger.Failure {
      throw BridgeError.coded(code: failure.code, message: failure.errorDescription ?? "动作 ID 无效")
    }
    let operation = args["operation"] as? String ?? ""
    guard actionId != nil, ["copy", "move", "trash", "restore"].contains(operation) else {
      return try performMappedMutation(args, onPublished: nil)
    }
    guard args["workspaceRoot"] as? String == root.path else {
      throw BridgeError.coded(code: "workspace_changed", message: "工作区已切换，请刷新文件列表。")
    }
    do {
      return try MozeFileActionLedger.mutateWithLedger(root: root, args: args) { onPublished in
        try performMappedMutation(args, onPublished: onPublished)
      }
    } catch let coded as BridgeError {
      throw coded
    } catch let failure as MozeFileActionLedger.Failure {
      throw BridgeError.coded(code: failure.code, message: failure.errorDescription ?? "文件操作未能确认")
    }
  }

  private func performMappedMutation(_ args: [String: Any],
                                     onPublished: ((String) throws -> Void)?) throws -> [String: Any] {
    do {
      return try performWorkspaceMutation(args, onPublished: onPublished)
    } catch let coded as BridgeError {
      throw coded
    } catch let error as NSError {
      let msg = error.localizedDescription
      if msg.contains("文件大小已变化") || msg.contains("文件已修改") {
        throw BridgeError.coded(code: "file_version_conflict", message: msg)
      }
      throw error
    }
  }

  private func createWorkspaceFileText(_ args: [String: Any]) throws -> [String: Any] {
    let root = try userWorkspaceRoot()
    if let expected = args["workspaceRoot"] as? String, expected != root.path {
      throw BridgeError.coded(code: "workspace_changed", message: "工作区已切换，请刷新文件列表。")
    }
    var merged = args
    merged["workspaceRoot"] = root.path
    do {
      return try MozeFileActionLedger.createWorkspaceText(root: root, args: merged)
    } catch let failure as MozeFileActionLedger.Failure {
      throw BridgeError.coded(code: failure.code, message: failure.errorDescription ?? "导出失败")
    }
  }

  private func appCacheDirectoryURL() -> URL {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    let name = Bundle.main.bundleIdentifier ?? "app.moze.macos"
    return base.appendingPathComponent(name, isDirectory: true)
  }

  private func appSupportAppDirectoryURL() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    let name = Bundle.main.bundleIdentifier ?? "app.moze.macos"
    return base.appendingPathComponent(name, isDirectory: true)
  }

  private func directoryBytes(_ url: URL, cap: Int = 20000) -> Int64 {
    guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
    guard let enumerator = FileManager.default.enumerator(
      at: url, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey],
      options: [.skipsHiddenFiles]) else { return 0 }
    var total: Int64 = 0
    var count = 0
    for case let fileURL as URL in enumerator {
      count += 1
      if count > cap { break }
      let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
      if vals?.isSymbolicLink == true {
        enumerator.skipDescendants()
        continue
      }
      total += Int64(vals?.fileSize ?? 0)
    }
    return total
  }

  private func mozeStorageOverviewInfo() throws -> [String: Any] {
    let fm = FileManager.default
    let cacheURL = appCacheDirectoryURL()
    let supportURL = appSupportAppDirectoryURL()
    let dlURL = supportURL.appendingPathComponent("downloads", isDirectory: true)
    let bakURL = supportURL.appendingPathComponent("Backups", isDirectory: true)
    let wsBytes: Int64 = (try? userWorkspaceRoot()).map { directoryBytes($0) } ?? 0
    let helperLlama = URL(fileURLWithPath: Bundle.main.bundlePath)
      .appendingPathComponent("Contents/Helpers/llama-server").path
    let isDaily = fm.fileExists(atPath: helperLlama)
    let info = Bundle.main.infoDictionary ?? [:]
    return [
      "cacheBytes": directoryBytes(cacheURL),
      "downloadsBytes": directoryBytes(dlURL),
      "projectMaterialsBytes": wsBytes,
      "backupBytes": directoryBytes(bakURL),
      "versionName": info["CFBundleShortVersionString"] as? String ?? "",
      "versionCode": Int64(info["CFBundleVersion"] as? String ?? "0") ?? 0,
      "packageName": Bundle.main.bundleIdentifier ?? "",
      "channel": isDaily ? "daily" : "community-byo",
      "apkCertSha256": "",
    ]
  }

  private func mozeClearAppCache() throws -> [String: Any] {
    let fm = FileManager.default
    let dir = appCacheDirectoryURL()
    let before = directoryBytes(dir)
    if let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
      for child in children {
        try? fm.removeItem(at: child)
      }
    }
    let after = directoryBytes(dir)
    return ["freedBytes": before - after, "cacheBytes": after]
  }

  private func sha256WorkspaceFileInfo(_ args: [String: Any]) throws -> [String: Any] {
    let root = try userWorkspaceRoot()
    guard args["workspaceRoot"] == nil || args["workspaceRoot"] as? String == root.path else {
      throw BridgeError.coded(code: "workspace_changed", message: "工作区已切换，请刷新文件列表。")
    }
    let path = args["path"] as? String ?? ""
    let parts = try workspaceParts(path, under: root)
    let parent = try scopedFolder(root, Array(parts.dropLast()))
    defer { Darwin.close(parent) }
    let info = try mutationFile(parent, name: parts.last!, args: args)
    let full = root.appendingPathComponent(parts.joined(separator: "/")).path
    guard let sha = MozeFileActionLedger.sha256OfFile(full) else {
      throw Self.error("文件无法读取。")
    }
    let ms = Int64(info.st_mtimespec.tv_sec) * 1000 + Int64(info.st_mtimespec.tv_nsec / 1_000_000)
    return ["sha256": sha, "size": info.st_size, "modified": ms]
  }

  private func reconcileWorkspaceFileAction(_ args: [String: Any]) throws -> [String: Any] {
    let root = try userWorkspaceRoot()
    guard args["workspaceRoot"] as? String == root.path else {
      throw BridgeError.coded(code: "workspace_changed", message: "工作区已切换，请刷新文件列表。")
    }
    let operation = args["operation"] as? String ?? ""
    guard ["copy", "move", "trash", "restore"].contains(operation) else {
      throw BridgeError.coded(code: "file_action_failed", message: "文件操作不受支持。")
    }
    do {
      let id = try MozeFileActionLedger.actionId(args["actionId"], required: true)!
      return try MozeFileActionLedger.reconcile(
        root: root, operation: operation, sourcePath: args["path"] as? String ?? "",
        directory: args["directory"] as? String,
        expectedSize: (args["expectedSize"] as? NSNumber)?.int64Value ?? -1,
        expectedModified: (args["expectedModified"] as? NSNumber)?.int64Value ?? -1,
        actionId: id, expectedSha256: args["expectedSha256"] as? String,
        confirmationScope: args["confirmationScope"] as? String)
    } catch let failure as MozeFileActionLedger.Failure {
      throw BridgeError.coded(code: failure.code, message: failure.errorDescription ?? "核对失败")
    }
  }

  private func performWorkspaceMutation(_ args: [String: Any],
                                        onPublished: ((String) throws -> Void)? = nil) throws -> [String: Any] {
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
      let out = result(saved)
      if let path = out["path"] as? String { try onPublished?(path) }
      return out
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
        let out = result(name)
        if let path = out["path"] as? String { try onPublished?(path) }
        return out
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
    let defaults = MozeDefaults.shared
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

  /// Read-only evidence query for one explicitly bound mail account and thread.
  private func v070FollowUpMail(_ args: [String: Any]) -> [String: Any] {
    guard let service = (args["service"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
          service == "gmail" || service == "outlook",
          let account = (args["accountId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          account.range(of: "^[A-Za-z0-9_.@:+-]{1,200}$", options: .regularExpression) != nil,
          let threadId = (args["threadId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          threadId.range(of: "^[A-Za-z0-9_.:=+@/-]{1,512}$", options: .regularExpression) != nil,
          let sinceNumber = args["sinceMs"] as? NSNumber,
          sinceNumber.doubleValue.isFinite,
          sinceNumber.doubleValue >= 0
    else { return ["ok": false, "code": "invalid", "messages": []] }
    let body: [String: Any] = [
      "service": service,
      "account": account,
      "threadId": threadId,
      "sinceMs": sinceNumber.int64Value,
    ]
    do {
      return try request("POST", "/api/moze/follow-up/mail", body: body)
    } catch {
      return ["ok": false, "code": "source_unavailable", "messages": []]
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
    (Bundle.main.object(forInfoDictionaryKey: "MozeRuntimeProfile") as? String) == "community-byo" ||
      Bundle.main.bundleIdentifier == "app.moze.community.macos"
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
    guard !MozeInstanceScope.isQaIsolated() else {
      return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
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
    if !MozeInstanceScope.isQaIsolated() {
      let trainerOut = "\(fm.homeDirectoryForCurrentUser.path)/human-style-trainer/out"
      dirs.append(("trainer", trainerOut, false))
    }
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
    let saved = MozeDefaults.shared.string(forKey: "moze.localLlm.selectedModel")
    let selected = [activePath, saved, models.first?["path"] as? String]
      .compactMap { $0 }
      .first { FileManager.default.fileExists(atPath: $0) }
    let savedCtx = MozeDefaults.shared.integer(forKey: "moze.localLlm.ctxSize")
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
      "autoStart": MozeDefaults.shared.bool(forKey: "moze.localLlm.autoStart"),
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
    let saved = MozeDefaults.shared.string(forKey: "moze.localLlm.selectedModel")
    guard let chosen = [modelPath, saved, models.first?["path"] as? String]
      .compactMap({ $0 })
      .first(where: { $0.lowercased().hasSuffix(".gguf") && FileManager.default.fileExists(atPath: $0) }) else {
      throw Self.error("未找到 .gguf 模型文件")
    }
    let savedCtx = MozeDefaults.shared.integer(forKey: "moze.localLlm.ctxSize")
    let effectiveCtx = max(2048, min(32768, requestedCtx ?? (savedCtx > 0 ? savedCtx : 8192)))
    stopLocalLlm()
    MozeDefaults.shared.set(chosen, forKey: "moze.localLlm.selectedModel")
    MozeDefaults.shared.set(effectiveCtx, forKey: "moze.localLlm.ctxSize")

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
    MozeDefaults.shared.set(dest.path, forKey: "moze.localLlm.selectedModel")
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
private func handoffPerformOnMainSync<T>(_ block: () -> T) -> T {
  if Thread.isMainThread { return block() }
  return DispatchQueue.main.sync(execute: block)
}

private func handoffOpenOnMacSync(_ url: URL) -> String {
  return handoffPerformOnMainSync {
    guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return "no_app" }
    return NSWorkspace.shared.open(url) ? "opened" : "no_app"
  }
}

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
    var pendingH264Bytes = 0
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
      // Avoid setting kVTCompressionPropertyKey_Quality alongside AverageBitRate /
      // DataRateLimits, which triggers VideoToolbox QP pumping (blocky squares).
      let bytesPerSecLimit = max(bitrate / 2, 4_000_000)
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
  private var heldMouseButton: CGMouseButton?
  private var inputSession: String?
  private var lastInputAt = Date.distantPast
  private var hostShowsCursor = true
  private var lastMouseLocation: CGPoint?
  private let handoffStore: MozeHandoffReceiptStore
  private let handoffActiveLock = NSLock()
  private var activeHandoffUploads = Set<String>()
  private var workspaceObservers: [NSObjectProtocol] = []
  private var screenParametersObserver: NSObjectProtocol?
  private var screenLockObserver: NSObjectProtocol?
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

  init(port: UInt16, token: String, handoffStore: MozeHandoffReceiptStore) {
    self.port = port
    self.token = token
    self.handoffStore = handoffStore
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
    installInputGuards()
    startIdleTimer()
    return true
  }

  func stop() {
    // Host fallback: a stopped server must never leave the mouse button down.
    releaseHeldInput(reason: "server stopped")
    removeInputGuards()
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

  private func installInputGuards() {
    if !workspaceObservers.isEmpty || screenLockObserver != nil || screenParametersObserver != nil { return }
    let center = NSWorkspace.shared.notificationCenter
    let names: [Notification.Name] = [
      NSWorkspace.willSleepNotification,
      NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
    ]
    for name in names {
      let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
        self?.releaseHeldInput(reason: "workspace changed")
      }
      workspaceObservers.append(token)
    }
    // Screen-parameter changes are posted by NSApplication on the default center, not by NSWorkspace.
    screenParametersObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
    ) { [weak self] _ in
      self?.releaseHeldInput(reason: "screen parameters changed")
    }
    screenLockObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: nil
    ) { [weak self] _ in
      self?.releaseHeldInput(reason: "screen locked")
    }
  }

  private func removeInputGuards() {
    let center = NSWorkspace.shared.notificationCenter
    for token in workspaceObservers { center.removeObserver(token) }
    workspaceObservers.removeAll()
    if let token = screenParametersObserver {
      NotificationCenter.default.removeObserver(token)
      screenParametersObserver = nil
    }
    if let token = screenLockObserver {
      DistributedNotificationCenter.default().removeObserver(token)
      screenLockObserver = nil
    }
  }

  private func releaseHeldInput(reason: String) {
    inputLock.lock()
    defer { inputLock.unlock() }
    releaseHeldInputLocked(reason: reason)
  }

  private func releaseHeldInputLocked(reason: String) {
    guard mouseDown else {
      heldMouseButton = nil
      return
    }
    let button = heldMouseButton ?? .left
    let location = lastMouseLocation ?? CGEvent(source: nil)?.location ?? CGPoint.zero
    let source = CGEventSource(stateID: .hidSystemState)
    let type: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
    if let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: button) {
      event.post(tap: .cghidEventTap)
    }
    mouseDown = false
    heldMouseButton = nil
    lastMouseLocation = location
    NSLog("[MozeMac] released held mouse input (%@)", reason)
  }

  /// Fallback used when the phone vanishes without sending an explicit release.
  @discardableResult
  private func releaseStaleHeldInput(maxIdle: TimeInterval) -> Bool {
    inputLock.lock()
    defer { inputLock.unlock() }
    guard mouseDown, Date().timeIntervalSince(lastInputAt) >= maxIdle else { return false }
    releaseHeldInputLocked(reason: "input idle")
    return true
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
    let picture = CGPreflightScreenCaptureAccess()
    let control = AXIsProcessTrusted()
    let reportedHome = MozeInstanceScope.isQaIsolated()
      ? ((try? MozeInstanceScope.dataDirectory(environment: ProcessInfo.processInfo.environment)) ?? "")
      : NSHomeDirectory()
    return [
      "ok": true,
      "available": true,
      "server": "moze-desktop/1",
      "port": Int(port),
      "running": isRunning,
      "streaming": streamRunning(),
      "screenRecording": picture,
      "accessibility": control,
      "controlAvailable": control,
      "capabilities": ["picture": picture, "control": control, "upload": true] as [String: Any],
      "width": Int(bounds.width.rounded()),
      "height": Int(bounds.height.rounded()),
      "pixelWidth": lastDisplay?.width ?? 0,
      "pixelHeight": lastDisplay?.height ?? 0,
      "home": reportedHome,
      "startedAt": Int(startedAt.timeIntervalSince1970 * 1000),
    ]
  }

  func requestPermissions() -> [String: Any] {
    if MozeInstanceScope.isQaIsolated() {
      return [
        "ok": false,
        "screenRecording": CGPreflightScreenCaptureAccess(),
        "accessibility": AXIsProcessTrusted(),
        "restartRequired": false,
        "hint": "QA 隔离模式不触发系统权限弹窗或打开系统设置。",
      ]
    }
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
    let targetPath = String(parts[1]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
    if targetPath == "/upload" {
      var uploadTimeout = timeval(tv_sec: 30, tv_usec: 0)
      setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &uploadTimeout, socklen_t(MemoryLayout<timeval>.size))
      setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &uploadTimeout, socklen_t(MemoryLayout<timeval>.size))
    }
    let limit = targetPath == "/upload" ? 384 * 1024 : targetPath == "/delegate" ? 512 * 1024 : 64 * 1024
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
      let requestedWidth = max(640, min(3_840, Int(request.query["maxWidth"] ?? request.query["width"] ?? "") ?? 2_560))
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
      let requestedWidth = max(480, min(3_840, Int(request.query["maxWidth"] ?? "") ?? 1_280))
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
      let maxWidth = max(320, min(3_840, Int(request.query["maxWidth"] ?? "") ?? 1_440))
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
    case ("POST", "/delegate"):
      let delegateBody = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
      replyJSON(client, status: 200, MozeV070Host.shared.desktopDelegate(delegateBody))
      return false
    case ("POST", "/upload"):
      let object = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
      let action = object["action"] as? String ?? ""
      if action == "verify" {
        replyJSON(client, status: 200, verifyUploadReceipt(object))
        return false
      }
      if action == "open" || action == "locate" {
        replyJSON(client, status: 200, performHandoffFileAction(action, object))
        return false
      }
      if action == "finish" {
        guard let id = object["id"] as? String, MozeHandoffReceiptStore.validUploadId(id) else {
          replyJSON(client, status: 400, ["ok": false, "error": "missing upload id"])
          return false
        }
        let plannedSize = (object["offset"] as? NSNumber)?.int64Value
        let plannedSha = object["sha256"] as? String
        guard handoffStore.rememberExpectation(uploadId: id, size: plannedSize, sha256: plannedSha) else {
          replyJSON(client, status: 500, ["ok": false, "error": "upload receipt store unavailable"])
          return false
        }
      }
      do {
        let response = try fileReceiver.receive(request.body)
        if action == "begin", response["ok"] as? Bool == true,
           let uploadId = response["id"] as? String {
          let rawTransfer = object["transferId"] as? String
          let validTransfer = rawTransfer == nil || MozeHandoffReceiptStore.validTransferId(rawTransfer)
          let requestedName = (object["name"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
          if !validTransfer || !handoffStore.rememberAttempt(
            uploadId: uploadId, transferId: rawTransfer, name: requestedName
          ) {
            _ = try? fileReceiver.receive(JSONSerialization.data(withJSONObject: ["action": "cancel", "id": uploadId]))
            replyJSON(client, status: 500, ["ok": false, "error": "upload receipt store unavailable"])
            return false
          }
          setHandoffActive(uploadId, true)
        }
        if action == "cancel", let id = object["id"] as? String {
          setHandoffActive(id, false)
        }
        if action == "finish", let id = object["id"] as? String {
          setHandoffActive(id, false)
          if response["ok"] as? Bool == true, let savedName = response["name"] as? String {
            let savedSize = (response["size"] as? NSNumber)?.int64Value ?? 0
            let savedSha = response["sha256"] as? String ?? ""
            let transferId = (object["transferId"] as? String) ?? handoffStore.transferId(forUploadId: id)
            let requested = handoffStore.requestedName(forUploadId: id)
            guard handoffStore.rememberReceipt(
              uploadId: id, transferId: transferId, requestedName: requested,
              savedName: savedName, size: savedSize, sha256: savedSha
            ) else {
              replyJSON(client, status: 500, ["ok": false, "error": "upload receipt could not be persisted"])
              return false
            }
            var augmented = response
            augmented["uploadId"] = id
            if let transferId { augmented["transferId"] = transferId }
            replyJSON(client, status: 200, augmented)
            return false
          }
        }
        replyJSON(client, status: 200, response)
      } catch {
        if action == "finish" || action == "cancel", let id = object["id"] as? String {
          setHandoffActive(id, false)
        }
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

  func activeHandoffUploadIds() -> Set<String> {
    handoffActiveLock.lock()
    defer { handoffActiveLock.unlock() }
    return activeHandoffUploads
  }

  private func setHandoffActive(_ uploadId: String, _ active: Bool) {
    handoffActiveLock.lock()
    if active {
      if activeHandoffUploads.count >= 16 {
        activeHandoffUploads.removeAll()
      }
      activeHandoffUploads.insert(uploadId)
    } else {
      activeHandoffUploads.remove(uploadId)
    }
    handoffActiveLock.unlock()
  }

  /// Read-only verify response keyed by the original uploadId and/or tx id.
  /// Legacy 506 clients also read `found`; malformed/missing mappings stay
  /// honest instead of reporting the peer has no file.
  private func verifyUploadReceipt(_ request: [String: Any]) -> [String: Any] {
    let rawId = request["id"] as? String
    let rawTransfer = request["transferId"] as? String
    if (rawId != nil && !MozeHandoffReceiptStore.validUploadId(rawId)) ||
       (rawTransfer != nil && !MozeHandoffReceiptStore.validTransferId(rawTransfer)) ||
       (rawId == nil && rawTransfer == nil) {
      return ["ok": false, "found": false, "status": "unable_to_verify"]
    }
    let resolution = handoffStore.resolve(
      uploadId: rawId, transferId: rawTransfer,
      activeUploads: activeHandoffUploadIds())
    let status = handoffStore.verifyStatus(resolution)
    if status == "found" {
      var reply: [String: Any] = [
        "ok": true, "found": true, "status": "found",
        "name": resolution.name ?? "", "size": resolution.size ?? 0,
        "sha256": resolution.sha256 ?? "", "folder": "Downloads/Moze",
      ]
      if let uploadId = resolution.uploadId { reply["uploadId"] = uploadId }
      if let transferId = resolution.transferId { reply["transferId"] = transferId }
      if let verifiedAt = resolution.verifiedAt { reply["verifiedAt"] = verifiedAt }
      return reply
    }
    if status == "processing" || status == "not_found" {
      var reply: [String: Any] = ["ok": true, "found": false, "status": status]
      if let detail = resolution.detail { reply["reason"] = detail }
      return reply
    }
    return ["ok": false, "found": false, "status": status]
  }

  /// User-triggered open/locate on the Mac. The Mac re-verifies its own
  /// persisted receipt and disk identity; no path comes from the phone.
  private func performHandoffFileAction(_ action: String, _ request: [String: Any]) -> [String: Any] {
    let rawId = request["id"] as? String
    let rawTransfer = request["transferId"] as? String
    let expectedName = request["name"] as? String
    let expectedSize = (request["size"] as? NSNumber)?.int64Value
    let expectedSha = request["sha256"] as? String
    guard (rawId == nil || MozeHandoffReceiptStore.validUploadId(rawId)),
          (rawTransfer == nil || MozeHandoffReceiptStore.validTransferId(rawTransfer)),
          let expectedName, MozeHandoffReceiptStore.safeName(expectedName),
          let expectedSize, expectedSize >= 0, expectedSize <= MozeHandoffReceiptStore.maxPhoneToMacBytes,
          expectedSha == nil || MozeHandoffReceiptStore.validSha256(expectedSha) else {
      return ["ok": false, "status": "failed"]
    }
    if rawId == nil && rawTransfer == nil {
      return ["ok": false, "status": "unable_to_verify"]
    }
    let resolution = handoffStore.resolve(
      uploadId: rawId, transferId: rawTransfer, activeUploads: activeHandoffUploadIds(),
      expectedName: expectedName, expectedSize: expectedSize, expectedSha: expectedSha)
    guard resolution.status == "found", let fileURL = resolution.fileURL else {
      let mapped: String
      switch resolution.status {
      case "moved", "replaced", "ambiguous", "missing", "unable_to_verify":
        mapped = resolution.status
      case "processing":
        mapped = "failed"
      default:
        mapped = "missing"
      }
      return ["ok": false, "status": mapped]
    }
    let outcome: String
    if action == "locate" {
      handoffPerformOnMainSync { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
      outcome = "located"
    } else {
      outcome = handoffOpenOnMacSync(fileURL)
    }
    if outcome == "opened" || outcome == "located" {
      var reply: [String: Any] = [
        "ok": true, "status": outcome,
        "name": resolution.name ?? expectedName,
        "size": resolution.size ?? expectedSize,
        "sha256": resolution.sha256 ?? "",
        "folder": "Downloads/Moze",
      ]
      if let uploadId = resolution.uploadId { reply["uploadId"] = uploadId }
      if let transferId = resolution.transferId { reply["transferId"] = transferId }
      return reply
    }
    return ["ok": false, "status": outcome]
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
      self.releaseStaleHeldInput(maxIdle: 30)
      if hasStream && !hasClients && idle > 30 {
        self.stopStream()
        self.releaseHeldInput(reason: "stream idle")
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

  private func startStreamIfNeeded(maxWidth: Int = 2_560, fps: Int = 60, bitrate: Int = 16_000_000, forceRestart: Bool = false) async {
    let boundedWidth = max(480, min(3_840, maxWidth))
    let boundedFps = max(15, min(60, fps))
    let boundedBitrate = max(1_000_000, min(45_000_000, bitrate))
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
      configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(boundedFps * 2))
      configuration.queueDepth = 8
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
      if isKeyframe {
        subscriber.pendingH264.removeAll()
        subscriber.pendingH264Bytes = 0
      } else if subscriber.pendingH264.count >= 10 ||
                  subscriber.pendingH264Bytes + packet.count > 1_536 * 1024 {
        subscriber.pendingH264.removeAll()
        subscriber.pendingH264Bytes = 0
        if !subscriber.needsKeyframe {
          subscriber.needsKeyframe = true
          forceNextKeyframe = true
        }
        return false
      }
      subscriber.pendingH264.append(packet)
      subscriber.pendingH264Bytes += packet.count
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
          let head = subscriber.pendingH264.removeFirst()
          subscriber.pendingH264Bytes = max(0, subscriber.pendingH264Bytes - head.count)
          return head
        }
        guard let nextPacket else { return }
        let ok = self.sendAll(subscriber.fd, nextPacket)
        if !ok {
          self.withCaptureLock {
            subscriber.pendingH264.removeAll()
            subscriber.pendingH264Bytes = 0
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
    if height > 4_320 {
      let down = 4_320.0 / Double(height)
      width = max(32, Int((Double(width) * down).rounded()))
      height = 4_320
    }
    width = max(32, min(maxWidth, ((width + 8) / 16) * 16))
    height = max(32, ((height + 8) / 16) * 16)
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
    var width = max(32, Int((sourceWidth * scale).rounded()))
    var height = max(32, Int((sourceHeight * scale).rounded()))
    width = max(32, min((maxWidth / 16) * 16, ((width + 8) / 16) * 16))
    height = max(32, ((height + 8) / 16) * 16)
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
    var actions: [[String: Any]] = []
    var requestedSession: String?
    var releases: [[String: Any]] = []
    for event in events {
      let type = event["type"] as? String ?? ""
      if type == "control" {
        // Session/generation fence: metadata is not counted as an action.
        if let session = event["session"] as? String, !session.isEmpty, session.count <= 128 {
          requestedSession = session
        }
        continue
      }
      if type == "release" {
        releases.append(event)
        continue
      }
      actions.append(event)
    }
    inputLock.lock()
    defer { inputLock.unlock() }
    if let requestedSession = requestedSession, requestedSession != inputSession {
      // A reconnected phone starts a fresh session. Never carry a held button
      // from the previous session into it.
      releaseHeldInputLocked(reason: "new input session")
      inputSession = requestedSession
    }
    // A release from an old session arriving after a reconnect must not lift a
    // button held by the newer session. Releases without a session keep the
    // legacy behavior so an explicit stop still frees a held button.
    let releaseRequested = releases.contains { event in
      guard let session = event["session"] as? String, !session.isEmpty else { return true }
      return inputSession == nil || session == inputSession
    }
    if releaseRequested {
      releaseHeldInputLocked(reason: "client release")
    }
    if actions.isEmpty {
      return ["ok": true, "applied": 0, "accessibility": AXIsProcessTrusted()]
    }
    guard AXIsProcessTrusted() else {
      return ["ok": false, "code": "accessibility_denied", "error": "Mac 还没有授予辅助功能权限"]
    }
    lastInputAt = Date()
    if actions.count == 1, let event = actions.first, event["type"] as? String == "readEditor" {
      guard let snapshot = editor.snapshot(event) else { return ["ok": true, "applied": 0] }
      return ["ok": true, "applied": 1, "editor": snapshot, "inputSeq": editor.currentSeq]
    }
    if actions.count == 1, let event = actions.first, event["type"] as? String == "openEditor" {
      let field = MozeAXTarget(expectedPID: withCaptureLock { activeWindowId == nil ? nil : activeWindowPid })
      let automatic = event["auto"] as? Bool == true
      if automatic && point(event).map({ field?.hit($0) == true }) != true {
        return ["ok": true, "applied": 1, "editor": ["mode": "unavailable"]]
      }
      return ["ok": true, "applied": 1, "editor": editor.open(field, automatic: automatic), "inputSeq": editor.currentSeq]
    }
    var applied = 0
    for event in actions {
      // Direct release fences carry an explicit session; never let an old
      // session's mouse-up lift a button held by the newer session.
      if let session = event["session"] as? String, !session.isEmpty,
         let current = inputSession, session != current { continue }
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
    return ["ok": true, "applied": applied, "accessibility": true, "cursor": currentCursorShape(), "inputSeq": editor.currentSeq]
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
    let action = event["action"] as? String ?? "move"
    let buttonName = event["button"] as? String ?? "left"
    // A revocation release may omit coordinates: lift the button wherever the
    // last held drag ended instead of rejecting the release.
    if action == "up" && (event["x"] == nil || event["y"] == nil) {
      let location = lastMouseLocation ?? CGEvent(source: nil)?.location ?? CGPoint.zero
      let button: CGMouseButton = buttonName == "right" ? .right : .left
      let source = CGEventSource(stateID: .hidSystemState)
      let type: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
      if let up = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: button) {
        up.post(tap: .cghidEventTap)
      }
      mouseDown = false
      heldMouseButton = nil
      lastMouseLocation = location
      return true
    }
    guard let location = point(event) else { return false }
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
      heldMouseButton = button
    case "up":
      post(button == .right ? .rightMouseUp : .leftMouseUp)
      mouseDown = false
      heldMouseButton = nil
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
      heldMouseButton = nil
    case "drag":
      if !mouseDown {
        post(.mouseMoved)
        usleep(18_000)
        post(button == .right ? .rightMouseDown : .leftMouseDown)
        mouseDown = true
        heldMouseButton = button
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

  private static let asciiKeyMap: [Character: (CGKeyCode, Bool)] = [
      "a": (0, false),
      "b": (11, false),
      "c": (8, false),
      "d": (2, false),
      "e": (14, false),
      "f": (3, false),
      "g": (5, false),
      "h": (4, false),
      "i": (34, false),
      "j": (38, false),
      "k": (40, false),
      "l": (37, false),
      "m": (46, false),
      "n": (45, false),
      "o": (31, false),
      "p": (35, false),
      "q": (12, false),
      "r": (15, false),
      "s": (1, false),
      "t": (17, false),
      "u": (32, false),
      "v": (9, false),
      "w": (13, false),
      "x": (7, false),
      "y": (16, false),
      "z": (6, false),
      "0": (29, false),
      "1": (18, false),
      "2": (19, false),
      "3": (20, false),
      "4": (21, false),
      "5": (23, false),
      "6": (22, false),
      "7": (26, false),
      "8": (28, false),
      "9": (25, false),
      "A": (0, true),
      "B": (11, true),
      "C": (8, true),
      "D": (2, true),
      "E": (14, true),
      "F": (3, true),
      "G": (5, true),
      "H": (4, true),
      "I": (34, true),
      "J": (38, true),
      "K": (40, true),
      "L": (37, true),
      "M": (46, true),
      "N": (45, true),
      "O": (31, true),
      "P": (35, true),
      "Q": (12, true),
      "R": (15, true),
      "S": (1, true),
      "T": (17, true),
      "U": (32, true),
      "V": (9, true),
      "W": (13, true),
      "X": (7, true),
      "Y": (16, true),
      "Z": (6, true),
      " ": (49, false),
      "-": (27, false),
      "=": (24, false),
      "[": (33, false),
      "]": (30, false),
      ",": (43, false),
      ".": (47, false),
      "/": (44, false),
      ";": (41, false),
      "'": (39, false),
      "\\": (42, false),
      "`": (50, false),
      "!": (18, true),
      "@": (19, true),
      "#": (20, true),
      "$": (21, true),
      "%": (23, true),
      "^": (22, true),
      "&": (26, true),
      "*": (28, true),
      "(": (25, true),
      ")": (29, true),
      "_": (27, true),
      "+": (24, true),
      "{": (33, true),
      "}": (30, true),
      "|": (42, true),
      ":": (41, true),
      "\"": (39, true),
      "<": (43, true),
      ">": (47, true),
      "?": (44, true),
      "~": (50, true)
  ]

  private func applyText(_ text: String, guarded: Bool) -> Bool {
    if text.utf16.count > 20 { return applyPaste(text, guarded: guarded) }
    if !guarded { ensureActiveWindowFrontmost() }
    let utf16 = Array(text.utf16)
    guard !utf16.isEmpty else { return false }
    if text.unicodeScalars.contains(where: { $0.value > 0x7F }) && utf16.count >= 4 {
      return applyPaste(text, guarded: guarded)
    }
    if utf16.count == 1, let scalar = text.unicodeScalars.first,
       let entry = Self.asciiKeyMap[Character(String(scalar))] {
      let source = CGEventSource(stateID: .hidSystemState)
      guard let down = CGEvent(keyboardEventSource: source, virtualKey: entry.0, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: entry.0, keyDown: false) else { return false }
      let flags: CGEventFlags = entry.1 ? [.maskShift] : []
      down.flags = flags
      up.flags = flags
      down.post(tap: .cghidEventTap)
      up.post(tap: .cghidEventTap)
      return true
    }
    let source = CGEventSource(stateID: .hidSystemState)
    var index = 0
    while index < utf16.count {
      let end = min(utf16.count, index + 8)
      let chunk = Array(utf16[index..<end])
      guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return false }
      chunk.withUnsafeBufferPointer { buffer in
        down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
      }
      if index > 0 { usleep(4000) }
      down.post(tap: .cghidEventTap)
      up.post(tap: .cghidEventTap)
      index = end
    }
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
    if MozeInstanceScope.isQaIsolated() {
      // QA must never inherit the host's /opt/homebrew PATH or launch a real
      // shell for a synthetic persona. Remote-command acceptance is out of
      // scope for the credential-isolation fixture.
      return ["status": "failed", "isError": true, "exitCode": -1, "stopped": false,
              "output": "QA isolation disables command execution"]
    }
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
  private func stageV070IntakeCopy(_ source: URL, prefix: String) throws -> [String: Any] {
    let accessed = source.startAccessingSecurityScopedResource()
    defer { if accessed { source.stopAccessingSecurityScopedResource() } }
    let data = try Data(contentsOf: source, options: .mappedIfSafe)
    guard !data.isEmpty, data.count <= 120 * 1024 * 1024 else {
      throw Self.error("文件为空或超过 120 MB")
    }
    let support = try supportDirectory()
    let dir = support.appendingPathComponent(
      "v070_inbox/\(prefix)_\(UUID().uuidString.prefix(8))", isDirectory: true
    )
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let leaf = safeLeaf(source.lastPathComponent)
    let target = dir.appendingPathComponent(leaf)
    try data.write(to: target, options: .atomic)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let mime = UTType(filenameExtension: source.pathExtension)?.preferredMIMEType
      ?? "application/octet-stream"
    return [
      "path": target.path, "name": target.lastPathComponent, "mime": mime,
      "bytes": data.count, "sha256": digest, "sourceUri": source.absoluteString,
    ]
  }

  private func emitV070LocalIntake(staged: [[String: Any]], source: String) {
    guard !staged.isEmpty else { return }
    let now = Date()
    let nowMs = Int64(now.timeIntervalSince1970 * 1000)
    let tz = TimeZone.current.secondsFromGMT(for: now) / 60
    let event: [String: Any] = [
      "eventId": "\(source)_\(UUID().uuidString.prefix(12))",
      "receivedAtMs": nowMs, "tzOffsetMinutes": tz,
      "text": "", "subject": "", "files": staged, "platform": "macos",
      "source": source,
    ]
    MozeV070Host.shared.emit(["type": "share", "event": event])
  }

  // Only a validated AppKit drop can mint this private temporary snapshot.
  func attachConfirmedChatFile(_ snapshot: ConfirmedChatDropFile) throws -> [String: Any] {
    let staged = try? stageV070IntakeCopy(snapshot.url, prefix: "drop")
    do {
      var result = try upload(url: snapshot.url)
      if let staged {
        result["localPath"] = staged["path"]
        result["sha256"] = staged["sha256"]
        result["bytes"] = staged["bytes"]
      }
      return result
    } catch {
      if let staged {
        emitV070LocalIntake(staged: [staged], source: "drop")
      }
      throw error
    }
  }
}
// END MOZE 404 NATIVE CHAT DROP

// MARK: - Moze 0.6.0 (600) F4 / F5 / F6 / D11 & Launch Queue
extension MozeFrontendBridge {
  private func v060ScopeDigest(_ workspace: String) throws -> String {
    let clean = workspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "local" : workspace.trimmingCharacters(in: .whitespacesAndNewlines)
    guard clean.range(of: #"^(local|mac:[A-Za-z0-9_-]{1,80})$"#, options: .regularExpression) != nil else {
      throw Self.error("Invalid workspace scope")
    }
    let digest = SHA256.hash(data: Data(clean.utf8))
    return digest.map { String(format: "%02x", $0) }.joined().prefix(24).description
  }

  private func v060DocsFile(_ workspace: String) throws -> URL {
    let dir = try supportDirectory().appendingPathComponent("moze_docs", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("\(try v060ScopeDigest(workspace)).json")
  }

  private func v060ReadEditableDocs(_ workspace: String) throws -> [String: Any] {
    let file = try v060DocsFile(workspace)
    guard FileManager.default.fileExists(atPath: file.path),
          let data = try? Data(contentsOf: file),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return ["schemaVersion": 1, "revision": 0, "docs": []]
    }
    return [
      "schemaVersion": obj["schemaVersion"] as? Int ?? 1,
      "revision": (obj["revision"] as? NSNumber)?.intValue ?? 0,
      "docs": obj["docs"] as? [[String: Any]] ?? [],
    ]
  }

  private func v060WriteEditableDocs(_ args: [String: Any]) throws -> [String: Any] {
    let workspace = args["workspace"] as? String ?? "local"
    let expectedRev = (args["expectedRevision"] as? NSNumber)?.intValue ?? 0
    let payloadJson = args["payloadJson"] as? String ?? ""
    guard let payloadData = payloadJson.data(using: .utf8),
          var parsed = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
      throw Self.error("Invalid document store JSON")
    }
    let file = try v060DocsFile(workspace)
    let current = try v060ReadEditableDocs(workspace)
    let currentRev = (current["revision"] as? NSNumber)?.intValue ?? 0
    if expectedRev != currentRev {
      return ["ok": false, "status": "revision_conflict", "diskState": current]
    }
    let nextRev = currentRev + 1
    parsed["schemaVersion"] = 1
    parsed["revision"] = nextRev
    let encoded = try JSONSerialization.data(withJSONObject: parsed, options: [.sortedKeys])
    macLaunchLock.lock()
    defer { macLaunchLock.unlock() }
    let latest = try v060ReadEditableDocs(workspace)
    let latestRev = (latest["revision"] as? NSNumber)?.intValue ?? 0
    if expectedRev != latestRev {
      return ["ok": false, "status": "revision_conflict", "diskState": latest]
    }
    var updated = parsed
    updated["schemaVersion"] = 1
    updated["revision"] = latestRev + 1
    let finalData = try JSONSerialization.data(withJSONObject: updated, options: [.sortedKeys])
    do {
      try finalData.write(to: file, options: .atomic)
    } catch let err as NSError {
      if err.domain == NSCocoaErrorDomain && err.code == NSFileWriteOutOfSpaceError ||
         (err.domain == NSPOSIXErrorDomain && err.code == Int(ENOSPC)) {
        return ["ok": false, "status": "disk_full", "error": "disk_full"]
      }
      throw err
    }
    return ["ok": true, "status": "saved", "revision": latestRev + 1]
  }

  private func v060ExportEditableDocument(_ args: [String: Any]) throws -> [String: Any] {
    let title = args["title"] as? String ?? "document"
    let format = args["format"] as? String == "txt" ? "txt" : "md"
    let content = args["content"] as? String ?? ""
    let suggested = (args["suggestedFileName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let allowOverwrite = args["allowOverwrite"] as? Bool == true
    let openAfterExport = args["openAfterExport"] as? Bool == true

    let rawStem = (suggested.isEmpty ? title : suggested)
      .replacingOccurrences(of: #"[/\\\x00-\x1f\x7f]"#, with: "_", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let cleaned = rawStem.hasPrefix(".") ? String(rawStem.dropFirst()) : rawStem
    let baseName = cleaned.isEmpty ? "document" : String(cleaned.prefix(120))
    let fileName = baseName.lowercased().hasSuffix(".\(format)") ? baseName : "\(baseName).\(format)"

    let exportsDir = try supportDirectory().appendingPathComponent("exports/moze_docs", isDirectory: true)
    try FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)
    let target = exportsDir.appendingPathComponent(fileName)
    let data = Data(content.utf8)

    let suggestAlternative: () -> String = {
      let ext = target.pathExtension
      let stem = target.deletingPathExtension().lastPathComponent
      for i in 1...999 {
        let candidate = "\(stem) (\(i)).\(ext)"
        if !FileManager.default.fileExists(atPath: exportsDir.appendingPathComponent(candidate).path) {
          return candidate
        }
      }
      return "\(stem)-\(Int(Date().timeIntervalSince1970)).\(ext)"
    }

    if !allowOverwrite {
      // Atomic exclusive create (O_CREAT | O_EXCL | O_NOFOLLOW) prevents TOCTOU overwrite.
      let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      if fd < 0 {
        let code = errno
        if code == EEXIST {
          return ["ok": false, "status": "file_exists", "fileName": fileName, "suggestedAlternative": suggestAlternative()]
        }
        if code == ENOSPC {
          return ["ok": false, "status": "disk_full", "error": "disk_full"]
        }
        throw Self.error("Export failed (errno \(code))")
      }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      do {
        try handle.write(contentsOf: data)
        fsync(fd)
      } catch let err as NSError {
        try? FileManager.default.removeItem(at: target)
        if err.domain == NSCocoaErrorDomain && err.code == NSFileWriteOutOfSpaceError ||
           (err.domain == NSPOSIXErrorDomain && err.code == Int(ENOSPC)) {
          return ["ok": false, "status": "disk_full", "error": "disk_full"]
        }
        throw err
      }
    } else {
      do {
        try data.write(to: target, options: .atomic)
      } catch let err as NSError {
        if err.domain == NSCocoaErrorDomain && err.code == NSFileWriteOutOfSpaceError ||
           (err.domain == NSPOSIXErrorDomain && err.code == Int(ENOSPC)) {
          return ["ok": false, "status": "disk_full", "error": "disk_full"]
        }
        throw err
      }
    }
    if openAfterExport {
      DispatchQueue.main.async {
        NSWorkspace.shared.activateFileViewerSelecting([target])
      }
    }
    return ["ok": true, "status": "exported", "fileName": target.lastPathComponent, "bytes": data.count]
  }

  private func v060OfferContinuationHandoff(_ args: [String: Any]) throws -> [String: Any] {
    try companionControlRequest("POST", "/handoff/offer-to-phone", body: args)
  }

  private func v060ListContinuationHandoffs(_ args: [String: Any]) throws -> [String: Any] {
    if let deviceId = (args["deviceId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
       !deviceId.isEmpty, Self.validPhoneWorkspaceID(deviceId) {
      return try companionControlRequest("GET", "/handoff/inbox?deviceId=\(safe(deviceId))")
    }
    return try companionControlRequest("GET", "/handoff/inbox")
  }

  private func v060RespondContinuationHandoff(_ args: [String: Any]) throws -> [String: Any] {
    let handoffId = try key(args["handoffId"])
    let decision = args["decision"] as? String ?? ""
    return try companionControlRequest("POST", "/handoff/\(handoffId)/respond", body: ["decision": decision])
  }

  private func v060VerifyContinuationHandoff(_ args: [String: Any]) throws -> [String: Any] {
    let handoffId = try key(args["handoffId"])
    var res = try companionControlRequest("GET", "/handoff/\(handoffId)/status")
    res["ok"] = true
    return res
  }

  private func v060RevokeContinuationHandoff(_ args: [String: Any]) throws -> [String: Any] {
    let handoffId = try key(args["handoffId"])
    return try companionControlRequest("POST", "/handoff/\(handoffId)/revoke", body: [:])
  }

  private func v060ReminderPermissionState() -> [String: Any] {
    if MozeInstanceScope.isQaIsolated() || Bundle.main.bundleURL.pathExtension != "app" || Bundle.main.bundleIdentifier == nil {
      return ["granted": false, "exactAlarmAllowed": false, "platform": "macos", "reason": "qa_isolated_in_app_only"]
    }
    let sem = DispatchSemaphore(value: 0)
    var granted = false
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      granted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
      sem.signal()
    }
    _ = sem.wait(timeout: .now() + 1.5)
    return [
      "granted": granted,
      "exactAlarmAllowed": granted,
      "platform": "macos",
      "reason": granted ? NSNull() : "system_notifications_disabled",
    ]
  }

  private func v060RemindersFile() throws -> URL {
    let dir = try supportDirectory()
    return dir.appendingPathComponent("moze_reminders.json")
  }

  private func v060ScheduleReminder(_ args: [String: Any]) throws -> [String: Any] {
    let reminderId = try key(args["reminderId"])
    let dueAtMs = (args["dueAtMs"] as? NSNumber)?.int64Value ?? 0
    guard dueAtMs > 0 else { throw Self.error("Invalid dueAtMs") }
    var items = (try? Data(contentsOf: v060RemindersFile()))
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
    items.removeAll { ($0["reminderId"] as? String) == reminderId }
    items.append(args)
    let data = try JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])
    try data.write(to: try v060RemindersFile(), options: .atomic)
    v060ArmReminderTimer(reminderId: reminderId, dueAtMs: dueAtMs, args: args)
    var state = v060ReminderPermissionState()
    state["scheduled"] = true
    state["reminderId"] = reminderId
    return state
  }

  @discardableResult
  private func v060CancelReminder(_ reminderIdRaw: String?) -> Bool {
    guard let reminderId = reminderIdRaw?.trimmingCharacters(in: .whitespacesAndNewlines), !reminderId.isEmpty else {
      return false
    }
    macLaunchLock.lock()
    macReminderTimers.removeValue(forKey: reminderId)?.cancel()
    macLaunchLock.unlock()
    if let file = try? v060RemindersFile(),
       let data = try? Data(contentsOf: file),
       var items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
      items.removeAll { ($0["reminderId"] as? String) == reminderId }
      if let encoded = try? JSONSerialization.data(withJSONObject: items, options: [.sortedKeys]) {
        try? encoded.write(to: file, options: .atomic)
      }
    }
    if !MozeInstanceScope.isQaIsolated(),
       Bundle.main.bundleURL.pathExtension == "app",
       Bundle.main.bundleIdentifier != nil {
      UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["followup:\(reminderId)"])
      UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["followup:\(reminderId)"])
    }
    return true
  }

  private func v060SyncReminders(_ items: [[String: Any]]) throws -> [String: Any] {
    let active = items.filter {
      let status = $0["status"] as? String ?? ""
      return status != "done" && status != "completed" && status != "cancelled"
    }
    let activeIds = Set(active.compactMap { $0["reminderId"] as? String })
    macLaunchLock.lock()
    let staleIds = macReminderTimers.keys.filter { !activeIds.contains($0) }
    for id in staleIds { macReminderTimers.removeValue(forKey: id)?.cancel() }
    macLaunchLock.unlock()
    let data = try JSONSerialization.data(withJSONObject: active, options: [.sortedKeys])
    try data.write(to: try v060RemindersFile(), options: .atomic)
    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
    for item in active {
      if let id = item["reminderId"] as? String,
         let due = (item["dueAtMs"] as? NSNumber)?.int64Value,
         due > nowMs {
        v060ArmReminderTimer(reminderId: id, dueAtMs: due, args: item)
      }
    }
    var state = v060ReminderPermissionState()
    state["synced"] = active.count
    return state
  }

  private func v060ArmReminderTimer(reminderId: String, dueAtMs: Int64, args: [String: Any], storeFile: URL? = nil) {
    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
    let delaySec = max(0.5, Double(dueAtMs - nowMs) / 1000.0)
    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
    timer.schedule(deadline: .now() + delaySec)
    timer.setEventHandler { [weak self] in
      self?.v060OnReminderDue(reminderId: reminderId, dueAtMs: dueAtMs, args: args, storeFile: storeFile)
    }
    macLaunchLock.lock()
    macReminderTimers.removeValue(forKey: reminderId)?.cancel()
    macReminderTimers[reminderId] = timer
    macLaunchLock.unlock()
    timer.resume()

    if !MozeInstanceScope.isQaIsolated(),
       Bundle.main.bundleURL.pathExtension == "app",
       Bundle.main.bundleIdentifier != nil {
      let content = UNMutableNotificationContent()
      if args["_v070"] as? Bool == true {
        content.title = (args["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Moze 提醒"
        content.body = (args["body"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "轻点打开查看安排"
      } else {
        content.title = "Follow-up reminder"
        content.body = "Click to return to the linked item"
      }
      var info: [AnyHashable: Any] = ["reminderId": reminderId, "dueAtMs": dueAtMs]
      for k in ["workspace", "deviceId", "botId", "groupId", "threadId", "messageId", "runId", "docId", "docVersionId"] {
        if let v = args[k] as? String, !v.isEmpty { info[k] = v }
      }
      content.userInfo = info
      let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delaySec, repeats: false)
      let req = UNNotificationRequest(identifier: "followup:\(reminderId)", content: content, trigger: trigger)
      UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
  }

  private func v060OnReminderDue(reminderId: String, dueAtMs: Int64, args: [String: Any], storeFile: URL? = nil) {
    macLaunchLock.lock()
    macReminderTimers.removeValue(forKey: reminderId)
    macLaunchLock.unlock()
    // Ensure reminder was not cancelled before firing.
    guard let file = storeFile ?? (try? v060RemindersFile()),
          let data = try? Data(contentsOf: file),
          let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
          items.contains(where: { ($0["reminderId"] as? String) == reminderId }) else {
      return
    }
    if !MozeInstanceScope.isQaIsolated(),
       Bundle.main.bundleURL.pathExtension == "app",
       Bundle.main.bundleIdentifier != nil {
      // System UNUserNotificationCenter handles banner presentation.
      return
    }
    // In QA/in-app mode, stage event so notification/reminder click tests work deterministically.
    var info: [AnyHashable: Any] = ["reminderId": reminderId, "dueAtMs": dueAtMs]
    for k in ["workspace", "deviceId", "botId", "groupId", "threadId", "messageId", "runId", "docId", "docVersionId"] {
      if let v = args[k] as? String, !v.isEmpty { info[k] = v }
    }
    handleNotificationLaunch(info)
  }

  func handleNotificationLaunch(_ userInfo: [AnyHashable: Any]) {
    let reminderId = userInfo["reminderId"] as? String
    let dueAtMs = (userInfo["dueAtMs"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970 * 1000)
    let eventId = reminderId.map { "rem_\($0)_\(dueAtMs)" } ?? UUID().uuidString
    var payload: [String: Any] = [
      "showWelcome": MozeDefaults.shared.bool(forKey: "moze.welcome.pending"),
      "fromNotification": true,
      "eventId": eventId,
      "launchAtMs": Int64(Date().timeIntervalSince1970 * 1000),
    ]
    for k in ["workspace", "deviceId", "botId", "groupId", "threadId", "messageId", "turnId", "runId", "noticeId", "reminderId", "docId", "docVersionId"] {
      if let v = userInfo[k] as? String, !v.isEmpty { payload[k] = v }
    }
    macLaunchLock.lock()
    let alreadyConsumed = consumedMacLaunchIds.contains(eventId)
    if !alreadyConsumed {
      pendingMacLaunchEvent = payload
    }
    let ch = mainFrontendChannel
    macLaunchLock.unlock()
    if !alreadyConsumed, let ch {
      DispatchQueue.main.async {
        ch.invokeMethod("launchTargetChanged", arguments: payload)
      }
    }
  }

  private func currentMacLaunchTarget() -> [String: Any] {
    macLaunchLock.lock()
    let pending = pendingMacLaunchEvent
    macLaunchLock.unlock()
    if let pending { return pending }
    return ["showWelcome": MozeDefaults.shared.bool(forKey: "moze.welcome.pending")]
  }

  private func consumeMacLaunchTarget(_ eventIdRaw: String?) -> Bool {
    guard let eventId = eventIdRaw?.trimmingCharacters(in: .whitespacesAndNewlines), !eventId.isEmpty else {
      return false
    }
    macLaunchLock.lock()
    defer { macLaunchLock.unlock() }
    guard let pending = pendingMacLaunchEvent, (pending["eventId"] as? String) == eventId else {
      return false
    }
    pendingMacLaunchEvent = nil
    if !consumedMacLaunchIds.contains(eventId) {
      consumedMacLaunchIds.append(eventId)
      if consumedMacLaunchIds.count > 64 { consumedMacLaunchIds.removeFirst() }
    }
    return true
  }

  private static let v060CacheSubdir = "moze_rebuildable_cache"
  private static let v060ActiveGraceSec: TimeInterval = 5.0

  private func v060IsSymlink(_ url: URL) -> Bool {
    var st = stat()
    guard lstat(url.path, &st) == 0 else { return false }
    return (st.st_mode & S_IFMT) == S_IFLNK
  }

  private func v060IsActiveTempName(_ name: String) -> Bool {
    let low = name.lowercased()
    return low.hasSuffix(".part") || low.hasSuffix(".tmp") || low.hasSuffix(".lock")
  }

  private func v060CombineStatus(_ a: String, _ b: String) -> String {
    if a == "restricted" || b == "restricted" { return "restricted" }
    if a == "unreadable" || b == "unreadable" { return "unreadable" }
    if a == "ok" || b == "ok" { return "ok" }
    return "empty"
  }

  private func v060FileStat(_ url: URL) -> (bytes: Int64, count: Int, status: String) {
    var st = stat()
    guard lstat(url.path, &st) == 0 else {
      return errno == ENOENT ? (0, 0, "empty") : (0, 0, "unreadable")
    }
    let kind = st.st_mode & S_IFMT
    if kind == S_IFLNK || kind != S_IFREG { return (0, 0, "restricted") }
    return (Int64(st.st_size), 1, "ok")
  }

  private func v060DirStatsSafe(_ url: URL, excludeChildName: String? = nil) -> (bytes: Int64, count: Int, status: String) {
    let fm = FileManager.default
    var st = stat()
    guard lstat(url.path, &st) == 0 else {
      return errno == ENOENT ? (0, 0, "empty") : (0, 0, "unreadable")
    }
    if (st.st_mode & S_IFMT) == S_IFLNK { return (0, 0, "restricted") }
    let rootReal = url.resolvingSymlinksInPath().path
    var bytes: Int64 = 0
    var count = 0
    var unreadable = false
    var stack: [URL] = [url]
    while let cur = stack.popLast() {
      guard let children = try? fm.contentsOfDirectory(at: cur, includingPropertiesForKeys: nil, options: []) else {
        unreadable = true
        continue
      }
      for child in children {
        if cur.path == url.path, let ex = excludeChildName, child.lastPathComponent == ex { continue }
        var cst = stat()
        guard lstat(child.path, &cst) == 0 else {
          unreadable = true
          continue
        }
        let kind = cst.st_mode & S_IFMT
        if kind == S_IFLNK { continue }
        let cReal = child.resolvingSymlinksInPath().path
        guard cReal.hasPrefix(rootReal + "/") || cReal == rootReal else { continue }
        if kind == S_IFDIR {
          stack.append(child)
        } else if kind == S_IFREG {
          bytes += Int64(cst.st_size)
          count += 1
        }
      }
    }
    let status = (unreadable && count == 0) ? "unreadable" : (count == 0 ? "empty" : "ok")
    return (bytes, count, status)
  }

  private func v060SafeCandidateStats(_ support: URL, _ root: URL) -> (bytes: Int64, count: Int, status: String) {
    if v060IsSymlink(support) || v060IsSymlink(root) { return (0, 0, "restricted") }
    var st = stat()
    guard lstat(root.path, &st) == 0 else {
      return errno == ENOENT ? (0, 0, "empty") : (0, 0, "unreadable")
    }
    if (st.st_mode & S_IFMT) != S_IFDIR { return (0, 0, "restricted") }
    let baseReal = support.resolvingSymlinksInPath().path
    let rootReal = root.resolvingSymlinksInPath().path
    guard rootReal.hasPrefix(baseReal + "/") else { return (0, 0, "restricted") }
    let nowSec = Date().timeIntervalSince1970
    var bytes: Int64 = 0
    var count = 0
    var unreadable = false
    var stack: [URL] = [root]
    let fm = FileManager.default
    while let cur = stack.popLast() {
      if v060IsSymlink(cur) { continue }
      guard let children = try? fm.contentsOfDirectory(at: cur, includingPropertiesForKeys: nil, options: []) else {
        unreadable = true
        continue
      }
      for child in children {
        var cst = stat()
        guard lstat(child.path, &cst) == 0 else { continue }
        let kind = cst.st_mode & S_IFMT
        if kind == S_IFLNK { continue }
        let cReal = child.resolvingSymlinksInPath().path
        guard cReal.hasPrefix(rootReal + "/") else { continue }
        if kind == S_IFDIR {
          stack.append(child)
        } else if kind == S_IFREG {
          if v060IsActiveTempName(child.lastPathComponent) { continue }
          let mtime = TimeInterval(cst.st_mtimespec.tv_sec)
          if nowSec - mtime < Self.v060ActiveGraceSec { continue }
          bytes += Int64(cst.st_size)
          count += 1
        }
      }
    }
    let status = (unreadable && count == 0) ? "unreadable" : (count == 0 ? "empty" : "ok")
    return (bytes, count, status)
  }

  private func v060StorageSummary(_ workspace: String) throws -> [String: Any] {
    let support = try supportDirectory()
    let cleanScope = workspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "local" : workspace.trimmingCharacters(in: .whitespacesAndNewlines)
    let wsDigest = try? v060ScopeDigest(cleanScope)

    let wsDocs: (bytes: Int64, count: Int, status: String) = wsDigest.map { v060FileStat(support.appendingPathComponent("moze_docs/\($0).json")) } ?? (bytes: 0, count: 0, status: "unreadable")
    let wsFiles: (bytes: Int64, count: Int, status: String) = (cleanScope == "local") ? v060DirStatsSafe(support.appendingPathComponent("workspaces/default")) : (bytes: 0, count: 0, status: "unknown_remote")

    let allDocs = v060DirStatsSafe(support.appendingPathComponent("moze_docs"))
    let docExports = v060DirStatsSafe(support.appendingPathComponent("exports/moze_docs"))
    let otherExports = v060DirStatsSafe(support.appendingPathComponent("exports"), excludeChildName: "moze_docs")
    let handoffs = v060DirStatsSafe(support.appendingPathComponent("handoff"))
    let models = v060DirStatsSafe(support.appendingPathComponent("models"))
    let userWs: (bytes: Int64, count: Int, status: String) = (try? userWorkspaceRoot()).map { v060DirStatsSafe($0) } ?? (bytes: 0, count: 0, status: "empty")
    let cacheRoot = support.appendingPathComponent(Self.v060CacheSubdir, isDirectory: true)
    let cache = v060SafeCandidateStats(support, cacheRoot)

    let protectedSpecs: [(String, String, String, String)] = [
      ("previews", "previews", "Board & HTML previews", "预览文件（未确认空闲前跳过）"),
      ("exports", "exports", "User exports & backups", "导出与备份文件"),
      ("handoff", "handoff", "Handoff upload ledger", "交接回执记录"),
      ("models", "models", "Local models", "本地模型文件"),
      ("workspace-phone", "workspace-phone", "Local server data", "本地服务数据"),
      ("phone-companion", "phone-companion", "Paired phone state", "配对设备状态"),
    ]
    var skippedCategories: [[String: Any]] = []
    var protectedBytes: Int64 = 0
    for (id, rel, en, zh) in protectedSpecs {
      let s = v060DirStatsSafe(support.appendingPathComponent(rel))
      if s.bytes > 0 || s.count > 0 || s.status == "unreadable" {
        protectedBytes += s.bytes
        skippedCategories.append([
          "id": id,
          "labelEn": en,
          "labelZh": zh,
          "bytes": s.bytes,
          "count": s.count,
          "status": s.status,
          "reason": "protected_active_or_user_data",
        ])
      }
    }

    let docsTotalBytes = allDocs.bytes + docExports.bytes
    let attachmentsBytes = otherExports.bytes + handoffs.bytes
    let candidates: [[String: Any]] = [[
      "id": Self.v060CacheSubdir,
      "labelEn": "Rebuildable app cache",
      "labelZh": "可重建应用缓存",
      "bytes": cache.bytes,
      "count": cache.count,
      "status": cache.status,
      "safeToClear": true,
    ]]

    return [
      "schemaVersion": 2,
      "workspace": cleanScope,
      "workspaceStats": [
        "docsBytes": wsDocs.bytes,
        "docsCount": wsDocs.count,
        "docsStatus": wsDocs.status,
        "handoffsBytes": handoffs.bytes,
        "handoffsCount": handoffs.count,
        "handoffsStatus": handoffs.status,
        "workspaceFilesBytes": wsFiles.bytes,
        "workspaceFilesCount": wsFiles.count,
        "workspaceFilesStatus": wsFiles.status,
      ],
      "deviceStats": [
        "docsBytes": docsTotalBytes,
        "docsCount": allDocs.count + docExports.count,
        "docsStatus": v060CombineStatus(allDocs.status, docExports.status),
        "attachmentsBytes": attachmentsBytes,
        "attachmentsCount": otherExports.count + handoffs.count,
        "attachmentsStatus": v060CombineStatus(otherExports.status, handoffs.status),
        "modelsBytes": models.bytes,
        "modelsCount": models.count,
        "modelsStatus": models.status,
        "userFilesBytes": userWs.bytes,
        "userFilesCount": userWs.count,
        "userFilesStatus": userWs.status,
        "rebuildableCacheBytes": cache.bytes,
        "rebuildableCacheCount": cache.count,
        "rebuildableCacheStatus": cache.status,
        "protectedCacheBytes": protectedBytes,
      ],
      "candidates": candidates,
      "skippedCategories": skippedCategories,
      "docsBytes": docsTotalBytes,
      "docsCount": allDocs.count + docExports.count,
      "attachmentsBytes": attachmentsBytes,
      "attachmentsCount": otherExports.count + handoffs.count,
      "rebuildableCacheBytes": cache.bytes,
      "rebuildableCacheCount": cache.count,
      "userFilesBytes": userWs.bytes,
      "userFilesCount": userWs.count,
      "totalBytes": docsTotalBytes + attachmentsBytes + models.bytes + userWs.bytes + cache.bytes + protectedBytes,
    ]
  }

  private func v060ClearRebuildableCache() throws -> [String: Any] {
    let support = try supportDirectory()
    let root = support.appendingPathComponent(Self.v060CacheSubdir, isDirectory: true)
    if v060IsSymlink(support) || v060IsSymlink(root) {
      return ["schemaVersion": 2, "status": "restricted", "clearedBytes": 0, "clearedCount": 0, "skippedCount": 1, "failedCount": 0, "remainingBytes": 0, "remainingCount": 0]
    }
    var st = stat()
    guard lstat(root.path, &st) == 0 else {
      let empty = errno == ENOENT
      return ["schemaVersion": 2, "status": empty ? "empty" : "unreadable", "clearedBytes": 0, "clearedCount": 0, "skippedCount": 0, "failedCount": empty ? 0 : 1, "remainingBytes": 0, "remainingCount": 0]
    }
    if (st.st_mode & S_IFMT) != S_IFDIR {
      return ["schemaVersion": 2, "status": "restricted", "clearedBytes": 0, "clearedCount": 0, "skippedCount": 1, "failedCount": 0, "remainingBytes": 0, "remainingCount": 0]
    }
    let baseReal = support.resolvingSymlinksInPath().path
    let rootReal = root.resolvingSymlinksInPath().path
    guard rootReal.hasPrefix(baseReal + "/") else {
      return ["schemaVersion": 2, "status": "restricted", "clearedBytes": 0, "clearedCount": 0, "skippedCount": 1, "failedCount": 0, "remainingBytes": 0, "remainingCount": 0]
    }
    let fm = FileManager.default
    let nowSec = Date().timeIntervalSince1970
    struct Snap { let url: URL; let size: Int64; let ino: UInt64; let dev: Int32; let mtimeSec: Int }
    var snaps: [Snap] = []
    var dirs: [URL] = []
    var skipped = 0
    var failed = 0
    var stack: [URL] = [root]
    while let cur = stack.popLast() {
      if v060IsSymlink(cur) { skipped += 1; continue }
      guard let children = try? fm.contentsOfDirectory(at: cur, includingPropertiesForKeys: nil, options: []) else {
        failed += 1
        continue
      }
      for child in children {
        var cst = stat()
        guard lstat(child.path, &cst) == 0 else { failed += 1; continue }
        let kind = cst.st_mode & S_IFMT
        if kind == S_IFLNK { skipped += 1; continue }
        let cReal = child.resolvingSymlinksInPath().path
        guard cReal.hasPrefix(rootReal + "/") else { skipped += 1; continue }
        if kind == S_IFDIR {
          dirs.append(child)
          stack.append(child)
        } else if kind == S_IFREG {
          if v060IsActiveTempName(child.lastPathComponent) || (nowSec - TimeInterval(cst.st_mtimespec.tv_sec) < Self.v060ActiveGraceSec) {
            skipped += 1
            continue
          }
          snaps.append(Snap(url: child, size: Int64(cst.st_size), ino: UInt64(cst.st_ino), dev: cst.st_dev, mtimeSec: cst.st_mtimespec.tv_sec))
        } else {
          skipped += 1
        }
      }
    }
    var clearedBytes: Int64 = 0
    var clearedCount = 0
    for snap in snaps {
      var rst = stat()
      guard lstat(snap.url.path, &rst) == 0 else { skipped += 1; continue }
      let kind = rst.st_mode & S_IFMT
      if kind == S_IFLNK || kind != S_IFREG || UInt64(rst.st_ino) != snap.ino || rst.st_dev != snap.dev || Int64(rst.st_size) != snap.size || rst.st_mtimespec.tv_sec != snap.mtimeSec {
        skipped += 1
        continue
      }
      let cReal = snap.url.resolvingSymlinksInPath().path
      guard cReal.hasPrefix(rootReal + "/") else { skipped += 1; continue }
      if unlink(snap.url.path) == 0 {
        clearedBytes += snap.size
        clearedCount += 1
      } else {
        failed += 1
      }
    }
    for d in dirs.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
      if v060IsSymlink(d) { continue }
      let dReal = d.resolvingSymlinksInPath().path
      guard dReal.hasPrefix(rootReal + "/") else { continue }
      if let contents = try? fm.contentsOfDirectory(atPath: d.path), contents.isEmpty {
        rmdir(d.path)
      }
    }
    let after = v060SafeCandidateStats(support, root)
    let status = (failed > 0 && clearedCount > 0) ? "partial" : (failed > 0 ? "failed" : (clearedCount == 0 && skipped > 0 ? "skipped_only" : (clearedCount == 0 ? "empty" : "ok")))
    return [
      "schemaVersion": 2,
      "status": status,
      "clearedBytes": clearedBytes,
      "clearedCount": clearedCount,
      "skippedCount": skipped,
      "failedCount": failed,
      "remainingBytes": after.bytes,
      "remainingCount": after.count,
    ]
  }
}

// MARK: - Moze 0.7.0 (700) platform host: intake/content, calendar, watch, delegation, voice, reminders

final class MozeV070Host: NSObject, FlutterStreamHandler, AVSpeechSynthesizerDelegate {
  static let shared = MozeV070Host()

  private let lock = NSLock()
  private var eventSink: FlutterEventSink?
  private var pendingEvents: [[String: Any]] = []
  private let eventStore = EKEventStore()
  private let workQueue = DispatchQueue(label: "app.moze.v070.host", qos: .userInitiated)
  private let watchQueue = DispatchQueue(label: "app.moze.v070.watch", qos: .utility)
  private var watchSources: [String: [DispatchSourceFileSystemObject]] = [:]
  private var watchDebounces: [String: DispatchWorkItem] = [:]

  // Speech / TTS state (single active session).
  private var speechRecognizer: SFSpeechRecognizer?
  private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
  private var speechTask: SFSpeechRecognitionTask?
  private var speechEngine: AVAudioEngine?
  private var speechTapInstalled = false
  private var speechSessionId: String?
  private var speechTextOnly = false
  private var speechListening = false
  private var speechGeneration = 0
  private var speechLastLevelAt: TimeInterval = 0
  private var speechRouteObserver: NSObjectProtocol?
  private var synth: AVSpeechSynthesizer?
  private var speaking = false
  private var speakingUtterance: AVSpeechUtterance?
  private var speakingSessionId: String?
  private var speechGuardsInstalled = false
  private var speechEventObservers: [NSObjectProtocol] = []
  private var speechOutputDeviceAddress = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultOutputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )
  private var speechInputDeviceAddress = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultInputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )
  private var speechOutputDeviceListener: AudioObjectPropertyListenerBlock?
  private var speechInputDeviceListener: AudioObjectPropertyListenerBlock?

  // MARK: event stream
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    lock.lock()
    eventSink = events
    let queued = pendingEvents
    pendingEvents.removeAll()
    lock.unlock()
    for item in queued { DispatchQueue.main.async { events(item) } }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    lock.lock(); eventSink = nil; lock.unlock()
    return nil
  }

  func emit(_ event: [String: Any]) {
    lock.lock()
    let sink = eventSink
    if sink == nil {
      if pendingEvents.count >= 256 { pendingEvents.removeFirst() }
      pendingEvents.append(event)
    }
    lock.unlock()
    if let sink {
      DispatchQueue.main.async { sink(event) }
    }
  }

  func handlesAsync(_ method: String) -> Bool {
    return ["v070PickFiles", "v070PickDirectory", "v070RequestCalendarPermission", "v070SpeechPermission", "v070SpeechStart", "v070ReminderPermission"].contains(method)
  }

  // MARK: support paths
  private func supportDir() -> URL? {
    guard let path = try? MozeInstanceScope.dataDirectory(environment: ProcessInfo.processInfo.environment) else { return nil }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func inboxDir() -> URL? {
    guard let base = supportDir() else { return nil }
    let dir = base.appendingPathComponent("v070_inbox", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func v070Any(_ value: Any?) -> Any { value ?? NSNull() }

  private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func sha256File(_ url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = (try? handle.read(upToCount: 256 * 1024)) ?? nil
      if let chunk, !chunk.isEmpty { hasher.update(data: chunk) } else { break }
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private func safeLeaf(_ raw: String?, fallback: String) -> String {
    var name = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
    if let slash = name.lastIndex(of: "\\") { name = String(name[name.index(after: slash)...]) }
    name = name.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    if name.isEmpty { name = fallback }
    if name.utf8.count > 180 {
      let ext = (name as NSString).pathExtension
      let stem = (name as NSString).deletingPathExtension
      name = String(stem.prefix(100)) + (ext.isEmpty ? "" : "." + String(ext.suffix(12)))
    }
    return name.isEmpty ? fallback : name
  }

  private func mimeFor(_ url: URL) -> String {
    if let type = UTType(filenameExtension: url.pathExtension), let mime = type.preferredMIMEType { return mime }
    return "application/octet-stream"
  }

  // MARK: async dispatch (file pickers, permissions, speech start)
  func handleAsync(_ method: String, args: [String: Any], result: @escaping FlutterResult) {
    switch method {
    case "v070PickFiles":
      pickFiles(source: (args["source"] as? String) ?? "files", result: result)
    case "v070PickDirectory":
      pickDirectory(purpose: (args["purpose"] as? String) ?? "watch", result: result)
    case "v070RequestCalendarPermission":
      DispatchQueue.main.async {
        if #available(macOS 14.0, *) {
          self.eventStore.requestFullAccessToEvents { _, _ in
            DispatchQueue.main.async { result(self.calendarStatus()) }
          }
        } else {
          self.eventStore.requestAccess(to: .event) { _, _ in
            DispatchQueue.main.async { result(self.calendarStatus()) }
          }
        }
      }
    case "v070SpeechPermission":
      DispatchQueue.main.async {
        self.speechPermission(request: args["request"] as? Bool == true, result: result)
      }
    case "v070SpeechStart":
      DispatchQueue.main.async {
        result(self.startSpeech(args))
      }
    case "v070ReminderPermission":
      reminderPermission(request: args["request"] as? Bool == true, result: result)
    default:
      result(FlutterError(code: "v070_unknown", message: "Unknown v070 method", details: nil))
    }
  }

  // MARK: pickers
  private func copyIntoInbox(_ source: URL, name: String?, maxBytes: Int64 = 120 * 1024 * 1024) -> [String: Any]? {
    guard let inbox = inboxDir() else { return nil }
    let fm = FileManager.default
    let accessed = source.startAccessingSecurityScopedResource()
    defer { if accessed { source.stopAccessingSecurityScopedResource() } }
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: source.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
    if let rv = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
       rv.isRegularFile == true, let size = rv.fileSize, Int64(size) <= maxBytes {
      let dir = inbox.appendingPathComponent("pick_\(UUID().uuidString.prefix(8))", isDirectory: true)
      do {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let leaf = safeLeaf(name ?? source.lastPathComponent, fallback: "shared_file")
        var target = dir.appendingPathComponent(leaf)
        var n = 1
        while fm.fileExists(atPath: target.path) {
          n += 1
          let ext = target.pathExtension
          let stem = (leaf as NSString).deletingPathExtension
          target = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
        }
        try fm.copyItem(at: source, to: target)
        let sizeNow = (try? fm.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? Int64(size)
        guard let digest = sha256File(target) else { try? fm.removeItem(at: target); return nil }
        return [
          "path": target.path, "name": target.lastPathComponent, "mime": mimeFor(target),
          "bytes": sizeNow, "sha256": digest, "sourceUri": source.absoluteString,
        ]
      } catch { return nil }
    }
    return nil
  }

  private func pickFiles(source: String, result: @escaping FlutterResult) {
    if source == "clipboard" {
      let pasteboard = NSPasteboard.general
      let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
      if !urls.isEmpty {
        workQueue.async {
          let files = urls.prefix(20).compactMap { self.copyIntoInbox($0, name: nil) }
          DispatchQueue.main.async {
            if files.isEmpty {
              result(["ok": false, "code": "file_unreadable",
                      "error": "剪贴板中的文件无法读取或过大", "files": []])
            } else {
              result(["ok": true, "files": files])
            }
          }
        }
        return
      }
      var files: [[String: Any]] = []
      let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let imageData: Data? = {
        if let png = pasteboard.data(forType: .png) { return png }
        guard let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
      }()
      if let inbox = inboxDir(), let png = imageData, png.count <= 40 * 1024 * 1024 {
        let dir = inbox.appendingPathComponent("paste_\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
          try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          let target = dir.appendingPathComponent("clipboard.png")
          try png.write(to: target, options: .atomic)
          files.append(["path": target.path, "name": target.lastPathComponent, "mime": "image/png",
                        "bytes": png.count, "sha256": sha256Hex(png), "sourceUri": "clipboard:"])
        } catch {}
      }
      DispatchQueue.main.async {
        if files.isEmpty && text.isEmpty, imageData != nil {
          result(["ok": false, "code": "file_unreadable",
                  "error": "剪贴板图片无法读取或过大", "files": []])
        } else {
          result(["ok": true, "files": files, "text": text])
        }
      }
      return
    }
    DispatchQueue.main.async {
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = true
      panel.resolvesAliases = false
      guard panel.runModal() == .OK, !panel.urls.isEmpty else {
        result(["ok": true, "files": [], "cancelled": true])
        return
      }
      let urls = Array(panel.urls.prefix(20))
      self.workQueue.async {
        let files = urls.compactMap { self.copyIntoInbox($0, name: nil) }
        DispatchQueue.main.async {
          if files.isEmpty {
            result(["ok": false, "code": "file_unreadable",
                    "error": "所选文件无法读取或过大", "files": []])
          } else {
            result(["ok": true, "files": files])
          }
        }
      }
    }
  }

  private func pickDirectory(purpose: String, result: @escaping FlutterResult) {
    let allowed = ["watch", "share", "prepDoc"]
    guard allowed.contains(purpose) else {
      result(["ok": false, "code": "bad_purpose", "error": "未知目录用途"])
      return
    }
    DispatchQueue.main.async {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.allowsMultipleSelection = false
      panel.canCreateDirectories = purpose == "prepDoc"
      panel.resolvesAliases = false
      guard panel.runModal() == .OK, let url = panel.url else {
        result(["ok": false, "code": "cancelled"])
        return
      }
      let key = self.v070DirKey(purpose)
      MozeDefaults.shared.set(url.path, forKey: key)
      if purpose == "watch" {
        self.installWatchSources(root: url, grantId: self.v070GrantId("watch"))
      }
      result([
        "ok": true, "grantId": self.v070GrantId(purpose), "label": url.lastPathComponent,
        "purpose": purpose, "platform": "macos",
      ])
    }
  }

  private func v070DirKey(_ purpose: String) -> String {
    switch purpose {
    case "share": return "moze.v070.shareDir"
    case "prepDoc": return "moze.v070.prepDir"
    default: return "moze.v070.watchDir"
    }
  }

  private func v070GrantId(_ purpose: String) -> String {
    switch purpose {
    case "share": return "mac_share"
    case "prepDoc": return "mac_prep"
    default: return "mac_watch"
    }
  }

  private func v070GrantPurpose(_ grantId: String) -> String? {
    switch grantId {
    case "mac_share": return "share"
    case "mac_prep": return "prepDoc"
    case "mac_watch": return "watch"
    default: return nil
    }
  }

  // MARK: real filesystem observation (directory vnode sources)
  /// Watches each directory in the user-selected tree with Dispatch vnode
  /// sources. The callback only wakes the deterministic snapshot/diff path;
  /// no file is read or previewed from the observer itself. Sources are
  /// rebuilt after a change so newly created subdirectories are included.
  private func installWatchSources(root: URL, grantId: String) {
    stopWatchSources(grantId)
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
      return
    }
    var dirs: [URL] = [root]
    if let enumerator = fm.enumerator(
      at: root,
      includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
      options: []
    ) {
      for case let url as URL in enumerator {
        let rel = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
        let depth = rel.split(separator: "/").count
        if depth > 4 { enumerator.skipDescendants(); continue }
        let leaf = url.lastPathComponent
        if leaf.hasPrefix(".") { enumerator.skipDescendants(); continue }
        guard let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              rv.isDirectory == true, rv.isSymbolicLink != true else { continue }
        dirs.append(url)
        if dirs.count >= 160 { break }
      }
    }
    var made: [DispatchSourceFileSystemObject] = []
    for dir in dirs {
      let fd = open(dir.path, O_EVTONLY)
      guard fd >= 0 else { continue }
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd,
        eventMask: [.write, .extend, .rename, .delete, .attrib],
        queue: watchQueue
      )
      source.setEventHandler { [weak self] in
        self?.scheduleWatchEmission(root: root, grantId: grantId)
      }
      source.setCancelHandler { close(fd) }
      source.resume()
      made.append(source)
    }
    lock.lock()
    watchSources[grantId] = made
    lock.unlock()
  }

  private func stopWatchSources(_ grantId: String) {
    lock.lock()
    let sources = watchSources.removeValue(forKey: grantId) ?? []
    let pending = watchDebounces.removeValue(forKey: grantId)
    lock.unlock()
    pending?.cancel()
    for source in sources {
      source.cancel()
    }
  }

  private func scheduleWatchEmission(root: URL, grantId: String) {
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      let now = Int64(Date().timeIntervalSince1970 * 1000)
      self.emit(["type": "watch", "grantId": grantId, "atMs": now])
      // Rebuild after the burst settles so newly created folders are watched.
      self.watchQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
        guard let self else { return }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir),
           isDir.boolValue, FileManager.default.isReadableFile(atPath: root.path) {
          self.installWatchSources(root: root, grantId: grantId)
        }
      }
    }
    lock.lock()
    watchDebounces[grantId]?.cancel()
    watchDebounces[grantId] = item
    lock.unlock()
    watchQueue.asyncAfter(deadline: .now() + 0.28, execute: item)
  }

  // MARK: calendar (EventKit)
  private func calendarStatus() -> [String: Any] {
    var readGranted = false
    var writeGranted = false
    if #available(macOS 14.0, *) {
      let status = EKEventStore.authorizationStatus(for: .event)
      switch status {
      case .fullAccess: readGranted = true; writeGranted = true
      case .writeOnly: writeGranted = true
      default: break
      }
    } else {
      let status = EKEventStore.authorizationStatus(for: .event)
      if status == .authorized { readGranted = true; writeGranted = true }
    }
    let reason: Any = !readGranted ? "read_permission_missing" : (!writeGranted ? "write_permission_missing" : (NSNull() as Any))
    return [
      "platform": "macos", "available": true, "readGranted": readGranted, "writeGranted": writeGranted,
      "reason": reason,
    ]
  }

  private func msDate(_ value: Any?) -> Int64 {
    if let n = value as? NSNumber { return n.int64Value }
    return 0
  }

  private func listCalendars() -> [String: Any] {
    let st = calendarStatus()
    guard st["readGranted"] as? Bool == true else {
      return ["ok": false, "status": "permission_denied", "code": "permission_denied", "error": "未授权读取日历"]
    }
    let defaultId = eventStore.defaultCalendarForNewEvents?.calendarIdentifier
    let calendars = eventStore.calendars(for: .event).map { cal -> [String: Any] in
      [
        "id": cal.calendarIdentifier, "name": cal.title, "account": cal.source.title,
        "color": NSNull(), "readOnly": !cal.allowsContentModifications,
        "primary": cal.calendarIdentifier == defaultId,
      ]
    }
    return ["ok": true, "calendars": calendars]
  }

  private func readCalendar(_ args: [String: Any]) -> [String: Any] {
    let st = calendarStatus()
    guard st["readGranted"] as? Bool == true else {
      return ["ok": false, "status": "permission_denied", "code": "permission_denied", "error": "未授权读取日历", "readGranted": false]
    }
    let fromMs = msDate(args["fromMs"]), toMs = msDate(args["toMs"])
    guard fromMs > 0, toMs > fromMs else {
      return ["ok": false, "status": "bad_range", "code": "bad_range", "error": "时间范围无效"]
    }
    let ids = (args["calendarIds"] as? [String]) ?? []
    let all = eventStore.calendars(for: .event)
    let calendars = ids.isEmpty ? nil : all.filter { ids.contains($0.calendarIdentifier) }
    let start = Date(timeIntervalSince1970: Double(fromMs) / 1000.0)
    let end = Date(timeIntervalSince1970: Double(toMs) / 1000.0)
    let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: calendars)
    var out: [[String: Any]] = []
    for event in eventStore.events(matching: predicate).sorted(by: { $0.startDate < $1.startDate }) {
      if out.count >= 600 { break }
      let s = Int64(event.startDate.timeIntervalSince1970 * 1000)
      let e = max(s + 1, Int64(event.endDate.timeIntervalSince1970 * 1000))
      let calId = event.calendar?.calendarIdentifier ?? ""
      let evId = event.eventIdentifier ?? event.calendarItemIdentifier
      let rrule = v070RruleString(from: event)
      out.append([
        "id": "cal_\(calId)_\(evId)_\(s)",
        "eventId": evId, "calendarId": calId,
        "title": (event.title ?? "").isEmpty ? "（无标题）" : (event.title ?? ""),
        "startAtMs": s, "endAtMs": e, "allDay": event.isAllDay,
        "location": v070Any(event.location),
        "availability": event.availability == .free ? "free" : "busy",
        "organizer": v070Any(event.organizer?.name),
        "rrule": v070Any(rrule),
        "recurring": event.hasRecurrenceRules || event.isDetached,
        "description": v070Any(event.notes),
        "dtstart": s, "timeZone": v070Any(event.timeZone?.identifier),
        "source": "device",
      ])
    }
    return ["ok": true, "events": out, "source": "device", "readAtMs": Int64(Date().timeIntervalSince1970 * 1000)]
  }

  private struct V070RecurrenceSpec {
    let frequency: EKRecurrenceFrequency
    let interval: Int
    let weekdays: [EKWeekday]
    let count: Int?
    let until: Date?
  }

  private func v070WeekdayCode(_ weekday: EKWeekday) -> String {
    switch weekday {
    case .sunday: return "SU"
    case .monday: return "MO"
    case .tuesday: return "TU"
    case .wednesday: return "WE"
    case .thursday: return "TH"
    case .friday: return "FR"
    case .saturday: return "SA"
    @unknown default: return ""
    }
  }

  private func v070Weekday(from code: String) -> EKWeekday? {
    switch code.uppercased() {
    case "SU": return .sunday
    case "MO": return .monday
    case "TU": return .tuesday
    case "WE": return .wednesday
    case "TH": return .thursday
    case "FR": return .friday
    case "SA": return .saturday
    default: return nil
    }
  }

  private func v070RruleString(from event: EKEvent) -> String? {
    guard let rule = event.recurrenceRules?.first else { return nil }
    var parts: [String] = []
    switch rule.frequency {
    case .daily: parts.append("FREQ=DAILY")
    case .weekly: parts.append("FREQ=WEEKLY")
    case .monthly: parts.append("FREQ=MONTHLY")
    case .yearly: parts.append("FREQ=YEARLY")
    @unknown default: return nil
    }
    if rule.interval > 1 { parts.append("INTERVAL=\(rule.interval)") }
    if let days = rule.daysOfTheWeek, !days.isEmpty {
      let codes = days.map { v070WeekdayCode($0.dayOfTheWeek) }.filter { !$0.isEmpty }
      if !codes.isEmpty { parts.append("BYDAY=\(codes.joined(separator: ","))") }
    }
    if let ending = rule.recurrenceEnd {
      if ending.occurrenceCount > 0 {
        parts.append("COUNT=\(ending.occurrenceCount)")
      } else if let endDate = ending.endDate {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        parts.append("UNTIL=\(formatter.string(from: endDate))")
      }
    }
    return parts.joined(separator: ";")
  }

  private func v070ParseRrule(_ raw: String?, timeZone: TimeZone) -> V070RecurrenceSpec? {
    guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return nil
    }
    var fields: [String: String] = [:]
    for segment in raw.split(separator: ";") {
      let pieces = segment.split(separator: "=", maxSplits: 1)
      if pieces.count == 2 {
        fields[String(pieces[0]).uppercased()] =
          String(pieces[1]).trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
    let frequency: EKRecurrenceFrequency
    switch (fields["FREQ"] ?? "").uppercased() {
    case "DAILY": frequency = .daily
    case "WEEKLY": frequency = .weekly
    case "MONTHLY": frequency = .monthly
    case "YEARLY": frequency = .yearly
    default: return nil
    }
    let interval = max(1, min(366, Int(fields["INTERVAL"] ?? "") ?? 1))
    var weekdays: [EKWeekday] = []
    if let rawDays = fields["BYDAY"] {
      for code in rawDays.split(separator: ",") {
        if let day = v070Weekday(from: String(code)),
           !weekdays.contains(where: { v070WeekdayCode($0) == v070WeekdayCode(day) }) {
          weekdays.append(day)
        }
      }
    }
    let count = Int(fields["COUNT"] ?? "").flatMap { $0 >= 1 && $0 <= 999 ? $0 : nil }
    var until: Date?
    if let rawUntil = fields["UNTIL"], !rawUntil.isEmpty {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = rawUntil.hasSuffix("Z")
        ? TimeZone(secondsFromGMT: 0)
        : timeZone
      formatter.dateFormat = rawUntil.contains("T") ? "yyyyMMdd'T'HHmmssX" : "yyyyMMdd"
      until = formatter.date(from: rawUntil)
      if until == nil {
        formatter.dateFormat = rawUntil.contains("T") ? "yyyyMMdd'T'HHmmss" : "yyyyMMdd"
        until = formatter.date(from: rawUntil.replacingOccurrences(of: "Z", with: ""))
      }
    }
    return V070RecurrenceSpec(
      frequency: frequency,
      interval: interval,
      weekdays: weekdays,
      count: count,
      until: count == nil ? until : nil
    )
  }

  private func v070SameRrule(
    _ lhs: String?,
    _ rhs: String?,
    timeZone: TimeZone
  ) -> Bool {
    let a = lhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let b = rhs?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if a.isEmpty && b.isEmpty { return true }
    guard let sa = v070ParseRrule(a, timeZone: timeZone),
          let sb = v070ParseRrule(b, timeZone: timeZone) else {
      return a.uppercased() == b.uppercased()
    }
    let daysA = sa.weekdays.map(v070WeekdayCode).sorted()
    let daysB = sb.weekdays.map(v070WeekdayCode).sorted()
    let untilMatches: Bool
    if let ua = sa.until, let ub = sb.until {
      untilMatches = abs(ua.timeIntervalSince(ub)) <= 1
    } else {
      untilMatches = sa.until == nil && sb.until == nil
    }
    return sa.frequency == sb.frequency &&
      sa.interval == sb.interval &&
      daysA == daysB &&
      sa.count == sb.count &&
      untilMatches
  }

  private func v070ApplyRrule(
    _ event: EKEvent,
    raw: String?,
    timeZone: TimeZone
  ) {
    let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !trimmed.isEmpty, let spec = v070ParseRrule(trimmed, timeZone: timeZone) else {
      event.recurrenceRules = nil
      return
    }
    let ending: EKRecurrenceEnd?
    if let count = spec.count {
      ending = EKRecurrenceEnd(occurrenceCount: max(1, count))
    } else if let until = spec.until {
      ending = EKRecurrenceEnd(end: until)
    } else {
      ending = nil
    }
    let days: [EKRecurrenceDayOfWeek]? = spec.weekdays.isEmpty
      ? nil
      : spec.weekdays.map {
          EKRecurrenceDayOfWeek(dayOfTheWeek: $0, weekNumber: 0)
        }
    let rule = EKRecurrenceRule(
      recurrenceWith: spec.frequency,
      interval: spec.interval,
      daysOfTheWeek: days,
      daysOfTheMonth: nil,
      monthsOfTheYear: nil,
      weeksOfTheYear: nil,
      daysOfTheYear: nil,
      setPositions: nil,
      end: ending
    )
    event.recurrenceRules = [rule]
  }

  private func v070AlarmMinutes(_ event: EKEvent) -> [Int] {
    let values = (event.alarms ?? []).compactMap { alarm -> Int? in
      guard alarm.absoluteDate == nil else { return nil }
      let minutes = Int((-alarm.relativeOffset / 60.0).rounded())
      return minutes >= 0 && minutes <= 10080 ? minutes : nil
    }
    return Array(Set(values)).sorted()
  }

  private func v070ExpectedMismatch(
    _ event: EKEvent,
    _ args: [String: Any]
  ) -> [String: Any]? {
    let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let start = Int64(event.startDate.timeIntervalSince1970 * 1000)
    let end = Int64(event.endDate.timeIntervalSince1970 * 1000)
    if let expectedTitle = args["expectedTitle"] as? String,
       expectedTitle.trimmingCharacters(in: .whitespacesAndNewlines) != title {
      return [
        "ok": false, "status": "conflict", "code": "conflict",
        "reason": "external_change",
        "error": "事件标题已被外部修改，停止旧写入",
        "currentTitle": title, "currentStartAtMs": start, "currentEndAtMs": end,
      ]
    }
    if let expectedStart = args["expectedStartAtMs"] as? NSNumber,
       abs(start - expectedStart.int64Value) > 1000 {
      return [
        "ok": false, "status": "conflict", "code": "conflict",
        "reason": "external_change",
        "error": "事件开始时间已被外部修改，停止旧写入",
        "currentTitle": title, "currentStartAtMs": start, "currentEndAtMs": end,
      ]
    }
    if let expectedEnd = args["expectedEndAtMs"] as? NSNumber,
       abs(end - expectedEnd.int64Value) > 1000 {
      return [
        "ok": false, "status": "conflict", "code": "conflict",
        "reason": "external_change",
        "error": "事件结束时间已被外部修改，停止旧写入",
        "currentStartAtMs": start, "currentEndAtMs": end,
      ]
    }
    if args["expectedLocation"] != nil {
      let expectedLocation = ((args["expectedLocation"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let currentLocation = (event.location ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if expectedLocation != currentLocation {
        return [
          "ok": false, "status": "conflict", "code": "conflict",
          "reason": "external_change",
          "error": "事件地点已被外部修改，停止旧写入",
          "currentLocation": currentLocation,
        ]
      }
    }
    if let expectedCalendar = args["expectedCalendarId"] as? String,
       !expectedCalendar.isEmpty,
       event.calendar?.calendarIdentifier != expectedCalendar {
      return [
        "ok": false, "status": "conflict", "code": "conflict",
        "reason": "external_change",
        "error": "事件已移动到其他系统日历，停止旧写入",
        "currentCalendarId": event.calendar?.calendarIdentifier ?? "",
      ]
    }
    if args["expectedRrule"] != nil {
      let tz = event.timeZone ?? TimeZone.current
      if !v070SameRrule(
        v070RruleString(from: event),
        args["expectedRrule"] as? String,
        timeZone: tz
      ) {
        return [
          "ok": false, "status": "conflict", "code": "conflict",
          "reason": "external_change",
          "error": "事件重复规则已被外部修改，停止旧写入",
          "currentRrule": v070Any(v070RruleString(from: event)),
        ]
      }
    }
    return nil
  }

  private func verifyEvent(_ event: EKEvent?, expected: [String: Any]) -> [String: Any] {
    guard let event else { return ["ok": false, "reason": "not_found"] }
    let title = event.title ?? ""
    let start = Int64(event.startDate.timeIntervalSince1970 * 1000)
    let end = Int64(event.endDate.timeIntervalSince1970 * 1000)
    let expTitle = expected["title"] as? String ?? ""
    let expStart = msDate(expected["startAtMs"])
    let expEnd = msDate(expected["endAtMs"])
    let expLoc = expected["location"] as? String
    var ok = title == expTitle && abs(start - expStart) <= 1000 && abs(end - expEnd) <= 1000
    if let expLoc {
      ok = ok &&
        (event.location ?? "").trimmingCharacters(in: .whitespacesAndNewlines) ==
        expLoc.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let expAllDay = expected["allDay"] as? Bool {
      ok = ok && event.isAllDay == expAllDay
    }
    if let expCalendar = expected["calendarId"] as? String, !expCalendar.isEmpty {
      ok = ok && event.calendar?.calendarIdentifier == expCalendar
    }
    if expected["rrule"] != nil {
      ok = ok && v070SameRrule(
        v070RruleString(from: event),
        expected["rrule"] as? String,
        timeZone: event.timeZone ?? TimeZone.current
      )
    }
    if let expectedMinutes = expected["reminderMinutes"] as? [Any] {
      let wanted = Array(Set(expectedMinutes.compactMap { ($0 as? NSNumber)?.intValue }
        .filter { $0 >= 0 && $0 <= 10080 })).sorted()
      ok = ok && v070AlarmMinutes(event) == wanted
    }
    let reason: Any = ok ? NSNull() : "readback_mismatch"
    return [
      "ok": ok, "eventId": v070Any(event.eventIdentifier ?? event.calendarItemIdentifier),
      "title": title, "startAtMs": start, "endAtMs": end,
      "location": v070Any(event.location),
      "allDay": event.isAllDay,
      "rrule": v070Any(v070RruleString(from: event)),
      "calendarId": event.calendar?.calendarIdentifier ?? "",
      "reminders": v070AlarmMinutes(event),
      "reason": reason,
    ]
  }

  private func v070FindOccurrence(
    in store: EKEventStore,
    master: EKEvent,
    occurrenceStartMs: Int64
  ) -> EKEvent? {
    let target = Date(timeIntervalSince1970: Double(occurrenceStartMs) / 1000.0)
    let duration = max(60, master.endDate.timeIntervalSince(master.startDate))
    let calendars = master.calendar.map { [$0] }
    let predicate = store.predicateForEvents(
      withStart: target.addingTimeInterval(-2),
      end: target.addingTimeInterval(duration + 2),
      calendars: calendars
    )
    let candidates = store.events(matching: predicate).filter { candidate in
      abs(candidate.startDate.timeIntervalSince(target)) <= 1.5 &&
        (candidate.calendarItemIdentifier == master.calendarItemIdentifier ||
          candidate.eventIdentifier == master.eventIdentifier)
    }
    return candidates.sorted {
      abs($0.startDate.timeIntervalSince(target)) <
        abs($1.startDate.timeIntervalSince(target))
    }.first
  }

  private func v070VerifySavedOccurrence(
    in store: EKEventStore,
    preferredId: String?,
    expectedStartMs: Int64,
    calendar: EKCalendar,
    expected: [String: Any]
  ) -> [String: Any] {
    if let preferredId, !preferredId.isEmpty,
       let direct = store.event(withIdentifier: preferredId),
       abs(Int64(direct.startDate.timeIntervalSince1970 * 1000) - expectedStartMs) <= 1000 {
      return verifyEvent(direct, expected: expected)
    }
    let target = Date(timeIntervalSince1970: Double(expectedStartMs) / 1000.0)
    let predicate = store.predicateForEvents(
      withStart: target.addingTimeInterval(-2),
      end: target.addingTimeInterval(3700),
      calendars: [calendar]
    )
    let expectedTitle = (expected["title"] as? String ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let match = store.events(matching: predicate)
      .filter {
        abs($0.startDate.timeIntervalSince(target)) <= 1.5 &&
          ($0.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == expectedTitle
      }
      .sorted {
        abs($0.startDate.timeIntervalSince(target)) <
          abs($1.startDate.timeIntervalSince(target))
      }
      .first
    return verifyEvent(match, expected: expected)
  }

  private func writeCalendar(_ args: [String: Any]) -> [String: Any] {
    let st = calendarStatus()
    guard st["readGranted"] as? Bool == true, st["writeGranted"] as? Bool == true else {
      return ["ok": false, "status": "permission_denied", "code": "permission_denied", "error": "未授权写入系统日历"]
    }
    let action = (args["action"] as? String) ?? "create"
    if action == "delete" {
      guard let rawId = args["eventId"] as? String, let event = (eventStore.event(withIdentifier: rawId) ?? (eventStore.calendarItem(withIdentifier: rawId) as? EKEvent)) else {
        return ["ok": false, "status": "conflict", "code": "conflict", "error": "事件已不存在"]
      }
      if let mismatch = v070ExpectedMismatch(event, args) {
        return mismatch
      }
      let recurring = event.hasRecurrenceRules
      let wholeSeries = args["wholeSeries"] as? Bool == true
      let confirmedSingle = args["confirmedSingle"] as? Bool == true
      if recurring && !wholeSeries && !confirmedSingle {
        return [
          "ok": false, "status": "requires_confirmation",
          "code": "requires_confirmation", "reason": "recurring_series",
          "error": "这是重复日程，请确认删除本次还是整个系列",
        ]
      }
      if event.hasAttendees && args["confirmedShared"] as? Bool != true {
        return ["ok": false, "status": "requires_confirmation", "code": "requires_confirmation", "reason": "shared_invite", "error": "这是多人邀请，请确认后再删除"]
      }
      if recurring && !wholeSeries {
        guard let occurrenceMs = (args["occurrenceStartAtMs"] as? NSNumber)?.int64Value,
              occurrenceMs > 0,
              let occurrence = v070FindOccurrence(
                in: eventStore,
                master: event,
                occurrenceStartMs: occurrenceMs
              ) else {
          return [
            "ok": false, "status": "bad_occurrence", "code": "bad_occurrence",
            "error": "找不到要取消的单次重复日程",
          ]
        }
        let exceptionId = occurrence.eventIdentifier
        do {
          try eventStore.remove(occurrence, span: .thisEvent, commit: true)
          let still = occurrenceMs > 0
            ? v070FindOccurrence(
                in: eventStore,
                master: event,
                occurrenceStartMs: occurrenceMs
              )
            : nil
          if let still, still.status != .canceled {
            return [
              "ok": false, "status": "verified_failed",
              "code": "verified_failed",
              "error": "单次重复日程移除后仍可读回，未报告成功",
            ]
          }
          return [
            "ok": true, "status": "deleted", "eventId": rawId,
            "exceptionEventId": v070Any(exceptionId),
            "masterEventId": rawId, "occurrenceStartAtMs": occurrenceMs,
            "recurring": true, "verified": ["ok": true],
          ]
        } catch {
          return [
            "ok": false, "status": "delete_failed", "code": "delete_failed",
            "error": error.localizedDescription,
          ]
        }
      }
      let span: EKSpan = recurring ? .futureEvents : .thisEvent
      do {
        try eventStore.remove(event, span: span, commit: true)
        let still = eventStore.event(withIdentifier: event.eventIdentifier ?? rawId)
        if still != nil {
          return [
            "ok": false, "status": "verified_failed", "code": "verified_failed",
            "error": "系统日历删除后仍可读回，未报告成功",
          ]
        }
        return [
          "ok": true, "status": "deleted", "eventId": rawId,
          "verified": ["ok": true], "recurring": recurring,
        ]
      } catch {
        return ["ok": false, "status": "delete_failed", "code": "delete_failed", "error": error.localizedDescription]
      }
    }
    let startMs = msDate(args["startAtMs"]), endMs = msDate(args["endAtMs"])
    let title = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard startMs > 0, endMs > startMs, !title.isEmpty else {
      return ["ok": false, "status": "bad_event", "code": "bad_event", "error": "日程标题或时间无效"]
    }
    let location = (args["location"] as? String ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let allDay = args["allDay"] as? Bool == true
    let timeZone = (args["timeZone"] as? String).flatMap { TimeZone(identifier: $0) }
      ?? TimeZone.current
    let rrule = (args["rrule"] as? String ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let minutes = ((args["reminderMinutes"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue }.filter { $0 >= 0 && $0 <= 10080 }.prefix(8)
    let expected: [String: Any] = [
      "title": String(title.prefix(500)), "startAtMs": startMs, "endAtMs": endMs,
      "location": location, "allDay": allDay, "rrule": rrule,
      "reminderMinutes": Array(minutes),
    ]
    func apply(_ event: EKEvent, includeRecurrence: Bool = true) {
      event.title = expected["title"] as? String
      event.startDate = Date(timeIntervalSince1970: Double(startMs) / 1000.0)
      event.endDate = Date(timeIntervalSince1970: Double(endMs) / 1000.0)
      event.isAllDay = allDay
      event.location = location.isEmpty ? nil : location
      if let desc = args["description"] as? String {
        let normalized = desc.trimmingCharacters(in: .whitespacesAndNewlines)
        event.notes = normalized.isEmpty ? nil : String(normalized.prefix(4000))
      }
      event.timeZone = timeZone
      event.alarms = minutes.map { EKAlarm(relativeOffset: -Double($0) * 60.0) }
      if includeRecurrence {
        v070ApplyRrule(event, raw: rrule, timeZone: timeZone)
      }
    }
    do {
      if action == "create" {
        guard let calId = args["calendarId"] as? String,
              let cal = eventStore.calendars(for: .event).first(where: { $0.calendarIdentifier == calId }) else {
          return ["ok": false, "status": "bad_event", "code": "bad_event", "error": "请选择可写的系统日历"]
        }
        let event = EKEvent(eventStore: eventStore)
        event.calendar = cal
        apply(event)
        var verifyExpected = expected
        verifyExpected["calendarId"] = cal.calendarIdentifier
        try eventStore.save(event, span: .thisEvent, commit: true)
        let verified = verifyEvent(eventStore.event(withIdentifier: event.eventIdentifier ?? ""), expected: verifyExpected)
        if verified["ok"] as? Bool != true {
          if let id = event.eventIdentifier, let saved = eventStore.event(withIdentifier: id) { try? eventStore.remove(saved, span: .thisEvent, commit: true) }
          return ["ok": false, "status": "verified_failed", "code": "verified_failed", "error": "系统日历回读校验失败，未报告已保存", "verified": verified]
        }
        return [
          "ok": true, "status": "saved",
          "eventId": event.eventIdentifier ?? "",
          "recurring": !rrule.isEmpty, "verified": verified,
        ]
      }
      if action == "update" {
        guard let rawId = args["eventId"] as? String, let event = (eventStore.event(withIdentifier: rawId) ?? (eventStore.calendarItem(withIdentifier: rawId) as? EKEvent)) else {
          return ["ok": false, "status": "conflict", "code": "conflict", "error": "事件已不存在"]
        }
        if let mismatch = v070ExpectedMismatch(event, args) {
          return mismatch
        }
        let existingRecurring = event.hasRecurrenceRules
        let wholeSeries = args["wholeSeries"] as? Bool == true
        let confirmedSingle = args["confirmedSingle"] as? Bool == true
        if existingRecurring && !wholeSeries && !confirmedSingle {
          return ["ok": false, "status": "requires_confirmation", "code": "requires_confirmation", "reason": "recurring_series", "error": "这是重复日程，请确认是只改本次还是整个系列"]
        }
        if event.hasAttendees && args["confirmedShared"] as? Bool != true {
          return ["ok": false, "status": "requires_confirmation", "code": "requires_confirmation", "reason": "shared_invite", "error": "这是多人邀请，请确认后再修改"]
        }
        if existingRecurring && !wholeSeries {
          guard let occurrenceMs = (args["occurrenceStartAtMs"] as? NSNumber)?.int64Value,
                occurrenceMs > 0,
                let occurrence = v070FindOccurrence(
                  in: eventStore,
                  master: event,
                  occurrenceStartMs: occurrenceMs
                ),
                let calendar = occurrence.calendar else {
            return [
              "ok": false, "status": "bad_occurrence",
              "code": "bad_occurrence",
              "error": "找不到要修改的单次重复日程",
            ]
          }
          apply(occurrence, includeRecurrence: false)
          let preferredId = occurrence.eventIdentifier
          try eventStore.save(occurrence, span: .thisEvent, commit: true)
          let verified = v070VerifySavedOccurrence(
            in: eventStore,
            preferredId: occurrence.eventIdentifier ?? preferredId,
            expectedStartMs: startMs,
            calendar: calendar,
            expected: expected
          )
          if verified["ok"] as? Bool != true {
            return [
              "ok": false, "status": "verified_failed",
              "code": "verified_failed",
              "error": "单次重复日程回读校验失败，未报告已保存",
              "verified": verified,
            ]
          }
          return [
            "ok": true, "status": "saved", "eventId": rawId,
            "exceptionEventId": occurrence.eventIdentifier ?? "",
            "masterEventId": rawId, "occurrenceStartAtMs": occurrenceMs,
            "recurring": true, "verified": verified,
          ]
        }
        apply(event)
        var verifyExpected = expected
        verifyExpected["calendarId"] = event.calendar?.calendarIdentifier ?? ""
        let span: EKSpan = (existingRecurring || !rrule.isEmpty) ? .futureEvents : .thisEvent
        try eventStore.save(event, span: span, commit: true)
        let verified = verifyEvent((eventStore.event(withIdentifier: event.eventIdentifier ?? "") ?? (eventStore.calendarItem(withIdentifier: event.calendarItemIdentifier) as? EKEvent)), expected: verifyExpected)
        if verified["ok"] as? Bool != true {
          return ["ok": false, "status": "verified_failed", "code": "verified_failed", "error": "系统日历回读校验失败，未报告已保存", "verified": verified]
        }
        return [
          "ok": true, "status": "saved",
          "eventId": event.eventIdentifier ?? rawId,
          "recurring": !rrule.isEmpty, "verified": verified,
        ]
      }
      return ["ok": false, "status": "bad_action", "code": "bad_action", "error": "未知日历操作"]
    } catch {
      return ["ok": false, "status": action == "update" ? "conflict" : "write_failed", "code": "write_failed", "error": error.localizedDescription]
    }
  }

  // MARK: local content analyze (text/PDF/offline OCR)
  private func analyzeContent(_ args: [String: Any]) -> [String: Any] {
    let path = args["path"] as? String ?? ""
    let url = URL(fileURLWithPath: path)
    let name = safeLeaf((args["name"] as? String)?.isEmpty == false ? args["name"] as? String : url.lastPathComponent, fallback: "file")
    let authorizedRoots = [inboxDir()?.path, FileManager.default.temporaryDirectory.path].compactMap { $0 }
    let standardized = url.standardizedFileURL.path
    guard authorizedRoots.contains(where: { standardized.hasPrefix($0 + "/") }),
          let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
          values.isRegularFile == true else {
      return ["ok": false, "kind": "error", "errorCode": "file_unreadable", "error": "文件不可读或不在允许的目录内"]
    }
    let size = Int64(values.fileSize ?? 0)
    guard size <= 120 * 1024 * 1024, let digest = sha256File(url) else {
      return ["ok": false, "kind": "error", "errorCode": "file_unreadable", "error": "文件不可读或过大"]
    }
    let mime = mimeFor(url)
    let ext = url.pathExtension.lowercased()
    var base: [String: Any] = [
      "ok": true, "path": url.path, "name": name, "mime": mime, "bytes": size, "sha256": digest,
    ]
    let textLike = mime.hasPrefix("text/") || ["txt", "md", "csv", "json", "log", "xml", "ics", "yaml", "yml"].contains(ext)
    if textLike {
      let data = (try? Data(contentsOf: url)) ?? Data()
      let clipped = data.prefix(512 * 1024)
      var text = String(data: clipped, encoding: .utf8) ?? String(data: clipped, encoding: .isoLatin1) ?? ""
      if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
      text = text.trimmingCharacters(in: .whitespacesAndNewlines)
      base["kind"] = "text"; base["text"] = text
      base["pages"] = [["page": 1, "text": text]]
      if data.count > 512 * 1024 { base["truncated"] = true }
      return base
    }
    if mime == "application/pdf" || ext == "pdf" {
      if let pdf = PDFDocument(url: url) {
        var pages: [[String: Any]] = []
        var all: [String] = []
        for index in 0..<min(pdf.pageCount, 80) {
          let text = (pdf.page(at: index)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          if !text.isEmpty { pages.append(["page": index + 1, "text": text]); all.append(text) }
        }
        let joined = all.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty {
          base["kind"] = "pdf"; base["text"] = joined; base["pages"] = pages
        } else {
          base["kind"] = "pdf_no_text"; base["text"] = ""; base["pages"] = []
          base["errorCode"] = "pdf_no_text"; base["error"] = "PDF 未提取到可用文字，已保留原件供手动填写"
        }
      } else {
        base["kind"] = "pdf_no_text"; base["text"] = ""; base["pages"] = []
        base["errorCode"] = "pdf_no_text"; base["error"] = "PDF 无法解析，已保留原件供手动填写"
      }
      return base
    }
    if mime.hasPrefix("image/") || ["png", "jpg", "jpeg", "webp", "heic", "bmp", "tiff"].contains(ext) {
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: 2600,
            ] as CFDictionary) else {
        base["kind"] = "image_no_text"; base["text"] = ""
        base["errorCode"] = "ocr_unavailable"; base["error"] = "无法读取图片，已保留原件供手动填写"
        return base
      }
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = true
      request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
      let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
      do {
        try handler.perform([request])
        let observations = request.results ?? []
        let width = Double(cgImage.width), height = Double(cgImage.height)
        var regions: [[String: Any]] = []
        var lines: [String] = []
        for obs in observations {
          guard let candidate = obs.topCandidates(1).first else { continue }
          let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
          if text.isEmpty { continue }
          lines.append(text)
          let box = obs.boundingBox
          regions.append([
            "text": text,
            "left": Double(box.minX) * width,
            "top": (1.0 - Double(box.maxY)) * height,
            "right": Double(box.maxX) * width,
            "bottom": (1.0 - Double(box.minY)) * height,
            "page": 1,
          ])
        }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if joined.isEmpty {
          base["kind"] = "image_no_text"; base["text"] = ""
          base["errorCode"] = "ocr_no_text"; base["error"] = "图片中未识别到可用文字，已保留原件供手动填写"
        } else {
          base["kind"] = "image_ocr"; base["text"] = joined; base["regions"] = regions
          base["ocrEngine"] = "macos_vision_on_device"
          base["ocrWidth"] = cgImage.width; base["ocrHeight"] = cgImage.height
        }
      } catch {
        base["kind"] = "image_no_text"; base["text"] = ""
        base["errorCode"] = "ocr_unavailable"; base["error"] = "离线图片文字识别不可用，已保留原件供手动填写"
      }
      return base
    }
    base["kind"] = "binary"; base["text"] = ""
    return base
  }

  // MARK: watch snapshot
  private func openWatchOriginal(_ args: [String: Any]) -> [String: Any] {
    let grantId = args["grantId"] as? String ?? ""
    guard let purpose = v070GrantPurpose(grantId), purpose == "watch" else {
      return ["ok": false, "code": "missing", "error": "监听目录授权不存在"]
    }
    guard let rootPath = MozeDefaults.shared.string(forKey: v070DirKey("watch")),
          !rootPath.isEmpty else {
      return ["ok": false, "code": "missing", "error": "尚未选择监听的目录"]
    }
    let raw = (args["relativePath"] as? String ?? "").replacingOccurrences(of: "\\", with: "/")
    let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty, clean.count <= 1024, !clean.hasPrefix("/") else {
      return ["ok": false, "code": "bad_path", "error": "原件路径无效"]
    }
    let parts = clean.split(separator: "/").map(String.init)
    guard !parts.isEmpty, parts.count <= 8,
          !parts.contains(where: { $0 == "." || $0 == ".." || $0.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) }) else {
      return ["ok": false, "code": "bad_path", "error": "原件路径无效"]
    }
    let fm = FileManager.default
    let root = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
    guard fm.fileExists(atPath: root.path), fm.isReadableFile(atPath: root.path) else {
      return ["ok": false, "code": "permission_revoked", "error": "目录权限已撤销，无法打开原件"]
    }
    let target = root.appendingPathComponent(clean).standardizedFileURL
    let rootPrefix = root.resolvingSymlinksInPath().path + "/"
    let resolved = target.resolvingSymlinksInPath().standardizedFileURL
    guard resolved.path.hasPrefix(rootPrefix) else {
      return ["ok": false, "code": "bad_path", "error": "原件不在已授权监听目录内"]
    }
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir), !isDir.boolValue,
          fm.isReadableFile(atPath: resolved.path) else {
      return ["ok": false, "code": "not_found", "error": "原件已移动、改名或不可读"]
    }
    let opened = v070OnMainSync { NSWorkspace.shared.open(resolved) }
    if opened {
      return ["ok": true, "opened": true]
    }
    return ["ok": false, "code": "no_handler", "error": "系统没有可用应用打开此文件"]
  }

  private func watchSnapshot(_ args: [String: Any]) -> [String: Any] {
    let grantId = args["grantId"] as? String ?? "mac_watch"
    guard let purpose = v070GrantPurpose(grantId), purpose == "watch" else {
      return ["ok": false, "code": "missing", "error": "监听目录不存在", "granted": false, "files": []]
    }
    guard let path = MozeDefaults.shared.string(forKey: v070DirKey("watch")), !path.isEmpty else {
      return ["ok": false, "code": "missing", "error": "尚未选择监听的目录", "granted": false, "files": []]
    }
    let root = URL(fileURLWithPath: path, isDirectory: true)
    var isDir: ObjCBool = false
    let fm = FileManager.default
    guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
      stopWatchSources(grantId)
      return ["ok": false, "code": "permission_revoked", "error": "监听目录已不可用或权限已撤销", "granted": false, "files": []]
    }
    guard fm.isReadableFile(atPath: root.path) else {
      stopWatchSources(grantId)
      return ["ok": false, "code": "permission_revoked", "error": "目录权限已撤销，停止读取和预览", "granted": false, "files": []]
    }
    installWatchSources(root: root, grantId: grantId)
    var files: [[String: Any]] = []
    var truncated = false
    let rootPath = root.standardizedFileURL.path + "/"
    if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey], options: [], errorHandler: { _, _ in true }) {
      for case let url as URL in enumerator {
        let rel = String(url.standardizedFileURL.path.dropFirst(rootPath.count))
        let depth = rel.split(separator: "/").count
        if depth > 4 { enumerator.skipDescendants(); continue }
        let leaf = url.lastPathComponent
        if leaf.hasPrefix(".") || leaf.lowercased().hasSuffix(".tmp") || leaf.lowercased().hasSuffix(".part") { continue }
        guard let rv = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
              rv.isRegularFile == true, rv.isSymbolicLink != true, let size = rv.fileSize, size <= 120 * 1024 * 1024 else { continue }
        if files.count >= 200 { truncated = true; break }
        guard let digest = sha256File(url) else { continue }
        let mime = mimeFor(url)
        let lower = leaf.lowercased()
        let textLike = mime.hasPrefix("text/") || mime == "application/json" || lower.hasSuffix(".csv") || lower.hasSuffix(".txt") || lower.hasSuffix(".md")
        var content: Any = NSNull()
        if textLike, let handle = try? FileHandle(forReadingFrom: url) {
          defer { try? handle.close() }
          let data = (try? handle.read(upToCount: 512 * 1024)) ?? Data()
          var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
          if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
          content = text
        }
        let modified = Int64((rv.contentModificationDate ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970 * 1000)
        files.append([
          "path": rel, "name": leaf, "relativePath": rel, "modifiedMs": modified,
          "bytes": size, "mime": mime, "content": content, "version": digest, "sha256": digest,
        ])
      }
    }
    files.sort { ($0["path"] as? String ?? "") < ($1["path"] as? String ?? "") }
    return [
      "ok": true, "granted": true, "files": files, "truncated": truncated,
      "checkedAtMs": Int64(Date().timeIntervalSince1970 * 1000), "label": root.lastPathComponent,
    ]
  }

  // MARK: delegation (share dir candidates -> phone; phone -> prep doc)
  private func shareDir() -> URL? {
    guard let path = MozeDefaults.shared.string(forKey: v070DirKey("share")), !path.isEmpty else { return nil }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
    return url
  }

  private func prepDir() -> URL? {
    guard let path = MozeDefaults.shared.string(forKey: v070DirKey("prepDoc")), !path.isEmpty else { return nil }
    let url = URL(fileURLWithPath: path, isDirectory: true)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
    return url
  }

  private func candidateId(_ rel: String) -> String {
    "cand_" + String(sha256Hex(Data(rel.utf8)).prefix(16))
  }

  private func listShareCandidates(name: String?) -> [[String: Any]] {
    guard let root = shareDir() else { return [] }
    let fm = FileManager.default
    let rootPath = root.standardizedFileURL.path + "/"
    var out: [[String: Any]] = []
    let wanted = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey], options: [], errorHandler: { _, _ in true }) {
      for case let url as URL in enumerator {
        let rel = String(url.standardizedFileURL.path.dropFirst(rootPath.count))
        if rel.split(separator: "/").count > 3 { enumerator.skipDescendants(); continue }
        let leaf = url.lastPathComponent
        if leaf.hasPrefix(".") { continue }
        if let wanted, !wanted.isEmpty, !leaf.lowercased().contains(wanted) { continue }
        guard let rv = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
              rv.isRegularFile == true, rv.isSymbolicLink != true, let size = rv.fileSize, size <= 250 * 1024 * 1024 else { continue }
        if out.count >= 20 { break }
        guard let digest = sha256File(url) else { continue }
        let modified = Int64((rv.contentModificationDate ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970 * 1000)
        out.append([
          "id": candidateId(rel), "name": leaf, "relativePath": rel, "bytes": size,
          "modifiedMs": modified, "sha256": digest, "version": digest,
          "mime": mimeFor(url),
        ])
      }
    }
    out.sort { ($0["relativePath"] as? String ?? "") < ($1["relativePath"] as? String ?? "") }
    return out
  }

  private func delegateList(name: String?) -> [String: Any] {
    guard let root = shareDir() else {
      return ["ok": false, "status": "needs_directory", "code": "needs_directory",
              "error": "请先在 Mac 端选择要共享的目录", "candidates": []]
    }
    return ["ok": true, "status": "listed", "sharedDirLabel": root.lastPathComponent,
            "candidates": listShareCandidates(name: name)]
  }

  private func delegateRead(_ body: [String: Any]) -> [String: Any] {
    guard let root = shareDir() else {
      return ["ok": false, "status": "needs_directory", "error": "共享目录尚未选择或不可用"]
    }
    guard let cid = body["candidateId"] as? String, cid.hasPrefix("cand_"),
          let offset = (body["offset"] as? NSNumber)?.int64Value, offset >= 0,
          let maxBytes = (body["maxBytes"] as? NSNumber)?.int64Value, maxBytes > 0 else {
      return ["ok": false, "status": "invalid", "error": "读取参数无效"]
    }
    let limit = min(maxBytes, 262_144)
    // Resolve only by re-enumerating the user-selected directory; never accept a path.
    guard let found = listShareCandidates(name: nil).first(where: { ($0["id"] as? String) == cid }),
          let rel = found["relativePath"] as? String,
          let sha = found["sha256"] as? String,
          let size = found["bytes"] as? Int64 else {
      return ["ok": false, "status": "not_found", "error": "候选文件已变化或不存在"]
    }
    let url = root.appendingPathComponent(rel)
    guard url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"),
          let handle = try? FileHandle(forReadingFrom: url) else {
      return ["ok": false, "status": "not_found", "error": "文件不可读"]
    }
    defer { try? handle.close() }
    do {
      try handle.seek(toOffset: UInt64(offset))
      let chunk = try handle.read(upToCount: Int(min(limit, max(Int64(0), size - offset)))) ?? Data()
      if chunk.isEmpty && offset < size { return ["ok": false, "status": "failed", "error": "读取分块失败"] }
      return [
        "ok": true, "status": "chunk", "candidateId": cid, "name": found["name"] ?? "",
        "size": size, "sha256": sha, "offset": offset,
        "nextOffset": offset + Int64(chunk.count),
        "chunkBase64": chunk.base64EncodedString(),
      ]
    } catch {
      return ["ok": false, "status": "failed", "error": error.localizedDescription]
    }
  }

  private func prepReceiptsFile() -> URL? {
    guard let base = supportDir() else { return nil }
    return base.appendingPathComponent("moze_v070_prep_receipts.json")
  }

  private func loadPrepReceipts() -> [String: [String: Any]] {
    guard let file = prepReceiptsFile(), let data = try? Data(contentsOf: file),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [:] }
    return obj
  }

  private func savePrepReceipts(_ receipts: [String: [String: Any]]) -> Bool {
    guard let file = prepReceiptsFile(), let data = try? JSONSerialization.data(withJSONObject: receipts, options: [.sortedKeys]) else { return false }
    return (try? data.write(to: file, options: .atomic)) != nil
  }

  private func delegateCreatePrepDoc(_ body: [String: Any]) -> [String: Any] {
    guard let dir = prepDir() else {
      return ["ok": false, "status": "needs_directory", "code": "needs_directory",
              "error": "请先在 Mac 端选择保存会前清单的目录"]
    }
    let planId = body["planId"] as? String ?? ""
    guard planId.range(of: #"^[A-Za-z0-9_.:-]{4,64}$"#, options: .regularExpression) != nil else {
      return ["ok": false, "status": "invalid", "error": "计划编号无效"]
    }
    let title = (body["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let content = body["content"] as? String ?? ""
    let fileName = safeLeaf(body["fileName"] as? String, fallback: "会前清单.md")
    guard !title.isEmpty, title.count <= 200, !content.isEmpty, content.utf8.count <= 300 * 1024,
          fileName.lowercased().hasSuffix(".md"), !fileName.lowercased().hasSuffix(".part") else {
      return ["ok": false, "status": "invalid", "error": "会前清单参数无效"]
    }
    let data = Data(content.utf8)
    let digest = sha256Hex(data)
    let dirPath = dir.standardizedFileURL.path + "/"
    lock.lock()
    defer { lock.unlock() }
    var receipts = loadPrepReceipts()
    if let prior = receipts[planId], let relName = prior["fileName"] as? String, let priorSha = prior["sha256"] as? String {
      let priorUrl = dir.appendingPathComponent(relName)
      if priorUrl.standardizedFileURL.path.hasPrefix(dirPath), let onDisk = try? Data(contentsOf: priorUrl), sha256Hex(onDisk) == priorSha {
        return [
          "ok": true, "status": "existing", "existing": true, "planId": planId,
          "fileName": relName, "location": priorUrl.path, "targetDirLabel": dir.lastPathComponent,
          "sha256": priorSha, "bytes": onDisk.count,
        ]
      }
      if priorUrl.standardizedFileURL.path.hasPrefix(dirPath), FileManager.default.fileExists(atPath: priorUrl.path) {
        return ["ok": false, "status": "needs_verify", "code": "needs_verify",
          "error": "已有回执与磁盘文件不一致，停在待核对，不会重复写入"]
      }
      // Missing prior output: verify failed; do not silently duplicate unless caller retries explicitly.
      return ["ok": false, "status": "needs_verify", "code": "needs_verify",
        "error": "之前写入的清单已不在目录中，请核对后再决定是否重写"]
    }
    var target = dir.appendingPathComponent(fileName)
    if FileManager.default.fileExists(atPath: target.path) {
      if let existing = try? Data(contentsOf: target), sha256Hex(existing) == digest {
        receipts[planId] = ["fileName": target.lastPathComponent, "sha256": digest, "bytes": existing.count, "createdAtMs": Int64(Date().timeIntervalSince1970 * 1000)]
        _ = savePrepReceipts(receipts)
        return ["ok": true, "status": "existing", "existing": true, "planId": planId,
                "fileName": target.lastPathComponent, "location": target.path,
                "targetDirLabel": dir.lastPathComponent, "sha256": digest, "bytes": existing.count]
      }
      let stem = (fileName as NSString).deletingPathExtension
      let ext = (fileName as NSString).pathExtension
      var n = 1
      repeat {
        n += 1
        let nextName = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
        target = dir.appendingPathComponent(nextName)
      } while FileManager.default.fileExists(atPath: target.path) && n < 100
      if FileManager.default.fileExists(atPath: target.path) {
        return ["ok": false, "status": "conflict", "error": "目标目录同名文件过多"]
      }
    }
    do {
      try data.write(to: target, options: [.withoutOverwriting, .atomic])
      guard let readBack = try? Data(contentsOf: target), readBack == data else {
        try? FileManager.default.removeItem(at: target)
        return ["ok": false, "status": "verified_failed", "error": "文件回读校验失败"]
      }
      let receipt: [String: Any] = [
        "fileName": target.lastPathComponent, "sha256": digest, "bytes": readBack.count,
        "createdAtMs": Int64(Date().timeIntervalSince1970 * 1000),
      ]
      receipts[planId] = receipt
      guard savePrepReceipts(receipts) else {
        return ["ok": false, "status": "verified_failed", "error": "回执保存失败，已写入文件但未确认完成"]
      }
      return [
        "ok": true, "status": "created", "existing": false, "planId": planId,
        "fileName": target.lastPathComponent, "location": target.path,
        "targetDirLabel": dir.lastPathComponent, "sha256": digest, "bytes": readBack.count,
      ]
    } catch {
      return ["ok": false, "status": "write_failed", "error": error.localizedDescription]
    }
  }

  private func delegateVerify(_ body: [String: Any]) -> [String: Any] {
    let planId = body["planId"] as? String ?? ""
    guard let dir = prepDir() else { return ["ok": false, "status": "needs_directory"] }
    lock.lock(); let receipts = loadPrepReceipts(); lock.unlock()
    guard let prior = receipts[planId], let name = prior["fileName"] as? String, let sha = prior["sha256"] as? String else {
      return ["ok": false, "status": "not_found"]
    }
    let url = dir.appendingPathComponent(name)
    guard url.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path + "/"),
          let data = try? Data(contentsOf: url) else {
      return ["ok": false, "status": "not_found", "error": "清单文件已不在原位置"]
    }
    let now = sha256Hex(data)
    return ["ok": now == sha, "status": now == sha ? "verified" : "replaced", "planId": planId,
            "fileName": name, "location": url.path, "sha256": now, "bytes": data.count]
  }

  /// Companion desktop `/delegate` endpoint (called only through the
  /// authenticated, file-grant-checked proxy).
  func desktopDelegate(_ body: [String: Any]) -> [String: Any] {
    let action = body["action"] as? String ?? ""
    switch action {
    case "list": return delegateList(name: body["name"] as? String)
    case "read": return delegateRead(body)
    case "createPrepDoc": return delegateCreatePrepDoc(body)
    case "verify": return delegateVerify(body)
    case "status":
      return ["ok": true, "sharedDir": v070Any(shareDir()?.lastPathComponent),
              "prepDir": v070Any(prepDir()?.lastPathComponent)]
    default: return ["ok": false, "status": "unsupported", "error": "未知委托动作"]
    }
  }

  private func fileAction(_ args: [String: Any]) -> [String: Any] {
    let action = args["action"] as? String ?? "open"
    let path = args["path"] as? String ?? ""
    let url = URL(fileURLWithPath: path).standardizedFileURL
    var roots = [FileManager.default.temporaryDirectory.standardizedFileURL.path]
    if let inbox = inboxDir() { roots.append(inbox.standardizedFileURL.path) }
    if let prep = prepDir() { roots.append(prep.standardizedFileURL.path) }
    guard roots.contains(where: { url.path.hasPrefix($0 + "/") }),
          let rv = try? url.resourceValues(forKeys: [.isRegularFileKey]), rv.isRegularFile == true else {
      return ["ok": false, "status": "invalid", "error": "文件不在此功能可打开的目录内"]
    }
    let ok: Bool
    if action == "locate" {
      handoffPerformOnMainSync { NSWorkspace.shared.activateFileViewerSelecting([url]) }
      ok = true
    } else {
      ok = handoffOpenOnMacSync(url) == "opened"
    }
    return ["ok": ok, "status": ok ? (action == "locate" ? "located" : "opened") : "failed", "name": url.lastPathComponent]
  }

  // MARK: reminders (local notifications + timers)
  private func v070RemindersFile() -> URL? {
    supportDir()?.appendingPathComponent("moze_v070_reminders.json")
  }

  private func syncReminders(_ rawItems: [Any]) -> [String: Any] {
    var active: [[String: Any]] = []
    for item in rawItems {
      guard let map = item as? [String: Any] else { continue }
      let status = map["status"] as? String ?? ""
      if status == "done" || status == "cancelled" || status == "completed" { continue }
      guard let id = (map["reminderId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
            let due = (map["dueAtMs"] as? NSNumber)?.int64Value, due > 0 else { continue }
      var kept = map
      kept["reminderId"] = id
      kept["dueAtMs"] = due
      kept["_v070"] = true
      active.append(kept)
    }
    guard let file = v070RemindersFile() else {
      return ["granted": false, "platform": "macos", "reason": "support_directory_unavailable", "synced": 0]
    }
    let oldIds: [String] = (try? Data(contentsOf: file))
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }?
      .compactMap { $0["reminderId"] as? String } ?? []
    let newIds = Set(active.compactMap { $0["reminderId"] as? String })
    for stale in oldIds where !newIds.contains(stale) {
      MozeFrontendBridge.shared.cancelV070ReminderTimer(stale)
    }
    do {
      let data = try JSONSerialization.data(withJSONObject: active, options: [.sortedKeys])
      try data.write(to: file, options: .atomic)
    } catch {
      return [
        "ok": false, "granted": false, "status": "persist_failed",
        "platform": "macos", "synced": 0,
        "error": "本地提醒清单保存失败：\(error.localizedDescription)",
      ]
    }
    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
    let notifAllowed: Bool
    let status = v070NotificationSync(timeout: 1.5)
    notifAllowed = status ?? false
    for item in active {
      guard let id = item["reminderId"] as? String, let due = (item["dueAtMs"] as? NSNumber)?.int64Value else { continue }
      if due > nowMs {
        MozeFrontendBridge.shared.armV070ReminderTimer(reminderId: id, dueAtMs: due, args: item, storeFile: file)
      }
    }
    let reason: Any = status == nil
      ? "notification_status_unavailable"
      : (notifAllowed ? (NSNull() as Any) : "system_notifications_disabled")
    return ["granted": notifAllowed, "platform": "macos", "synced": active.count, "reason": reason]
  }

  private func v070NotificationSync(timeout: TimeInterval) -> Bool? {
    let sem = DispatchSemaphore(value: 0)
    var allowed = false
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
      sem.signal()
    }
    if sem.wait(timeout: .now() + timeout) == .success { return allowed }
    return nil
  }

  private func v070ReminderPermissionState() -> [String: Any] {
    if MozeInstanceScope.isQaIsolated() || Bundle.main.bundleURL.pathExtension != "app" ||
        Bundle.main.bundleIdentifier == nil {
      return [
        "granted": false, "exactAlarmAllowed": false, "platform": "macos",
        "reason": "qa_isolated_in_app_only",
      ]
    }
    let sem = DispatchSemaphore(value: 0)
    var granted = false
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      granted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
      sem.signal()
    }
    _ = sem.wait(timeout: .now() + 1.5)
    return [
      "granted": granted,
      "exactAlarmAllowed": granted,
      "platform": "macos",
      "reason": granted ? NSNull() : "system_notifications_disabled",
    ]
  }

  private func reminderPermission(request: Bool, result: @escaping FlutterResult) {
    let state = v070ReminderPermissionState()
    guard request, state["reason"] as? String != "qa_isolated_in_app_only" else {
      result(state)
      return
    }
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
      DispatchQueue.main.async {
        result(self.v070ReminderPermissionState())
      }
    }
  }

  // MARK: sync method switch (called from MozeFrontendBridge.handle on worker queue)
  func handleSync(_ method: String, args: [String: Any]) throws -> Any? {
    switch method {
    case "v070TakePendingShare": return ["ok": true, "events": []]
    case "v070AckShare": return ["ok": true]
    case "v070ContentAnalyze": return analyzeContent(args)
    case "v070WatchSnapshot": return watchSnapshot(args)
    case "v070WatchOpen": return openWatchOriginal(args)
    case "v070WatchRelease":
      let grantId = args["grantId"] as? String ?? "mac_watch"
      if let purpose = v070GrantPurpose(grantId) {
        stopWatchSources(grantId)
        MozeDefaults.shared.removeObject(forKey: v070DirKey(purpose))
        return ["ok": true]
      }
      return ["ok": false]
    case "v070CalendarStatus": return calendarStatus()
    case "v070ListCalendars": return listCalendars()
    case "v070ReadCalendar": return readCalendar(args)
    case "v070WriteCalendarEvent": return writeCalendar(args)
    case "v070DelegateList": return delegateList(name: args["name"] as? String)
    case "v070DelegateFetch":
      return ["ok": false, "status": "not_supported", "error": "Mac 端不需要从自身取文件"]
    case "v070DelegatePrepDoc": return delegateCreatePrepDoc(args)
    case "v070DelegateVerify": return delegateVerify(args)
    case "v070ComputerCapabilities":
      return [
        "ok": false, "status": "unsupported",
        "error": "macOS 端负责向已配对手机提供能力，不需要再向另一台 Mac 委托。",
      ]
    case "v070FileAction": return fileAction(args)
    case "v070SpeechPermission":
      return v070OnMainSync { self.speechPermissionState(request: false) }
    case "v070SpeechStart":
      return v070OnMainSync { self.startSpeech(args) }
    case "v070SpeechStop":
      let reason = args["reason"] as? String ?? "user"
      v070OnMainSync { self.stopSpeechInternal(reason: reason, emit: true, stopTts: true) }
      return ["ok": true]
    case "v070Speak":
      return v070OnMainSync { self.speak(args) }
    case "v070StopSpeaking":
      let sid = args["sessionId"] as? String
      let reply = v070OnMainSync { () -> [String: Any] in
        if let sid, !sid.isEmpty, let current = self.speechSessionId, sid != current {
          return ["ok": true, "stopped": false, "stale": true]
        }
        self.stopTts()
        return ["ok": true, "stopped": true]
      }
      return reply
    case "v070SyncReminders":
      return syncReminders((args["items"] as? [Any]) ?? [])
    case "v070ReminderPermission":
      return v070ReminderPermissionState()
    case "v070PickFiles", "v070PickDirectory", "v070RequestCalendarPermission":
      // Async methods are intercepted before the general dispatcher; keep
      // parity cases honest if called directly.
      return ["ok": false, "code": "async_only", "error": "此方法需要在主线程异步调用"]
    default:
      return ["ok": false, "code": "unsupported", "error": "不支持的方法"]
    }
  }

  private func v070OnMainSync<T>(_ block: @escaping () -> T) -> T {
    if Thread.isMainThread { return block() }
    let sem = DispatchSemaphore(value: 0)
    var value: T!
    DispatchQueue.main.async {
      value = block()
      sem.signal()
    }
    sem.wait()
    return value
  }

  // MARK: speech permissions + recognition + TTS (implemented below)
  /// 在触碰任何 TCC 受保护接口前先核对当前运行 bundle 的 Info.plist 用途说明。
  /// TCC 对缺失 key 的进程直接 SIGABRT（不可捕获），此自检把硬崩溃降级为可控错误返回。
  private func speechUsageKeysPresent() -> (mic: Bool, speech: Bool) {
    let dict = Bundle.main.infoDictionary ?? [:]
    let micStr = (dict["NSMicrophoneUsageDescription"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let spStr = (dict["NSSpeechRecognitionUsageDescription"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return (mic: !micStr.isEmpty, speech: !spStr.isEmpty)
  }

  /// 纯只读探测麦克风输入设备是否可用（不初始化 AVAudioEngine.inputNode，不触碰 CoreAudio AUHAL/TCC）。
  private func audioInputAvailable() -> Bool {
    if #available(macOS 14.0, *) {
      let session = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.microphone, .external],
        mediaType: .audio,
        position: .unspecified
      )
      return !session.devices.isEmpty
    } else {
      return !AVCaptureDevice.devices(for: .audio).isEmpty
    }
  }

  func speechPermissionState(request: Bool) -> [String: Any] {
    let keys = speechUsageKeysPresent()
    let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    let micGranted = micStatus == .authorized
    // 只有 usage description 存在时才查询语音识别授权状态，绝不触碰可能触发 TCC 崩溃的路径
    let speechStatus: SFSpeechRecognizerAuthorizationStatus = keys.speech ? SFSpeechRecognizer.authorizationStatus() : .denied
    let locale = Locale(identifier: Locale.preferredLanguages.first ?? "zh-CN")
    let recognizer = SFSpeechRecognizer(locale: locale)
    let available = keys.speech && recognizer?.isAvailable == true
    let onDevice = available && recognizer?.supportsOnDeviceRecognition == true
    let speechAllowed = keys.speech && speechStatus == .authorized
    let inputAvailable = audioInputAvailable()
    let reason: Any = !keys.speech || !keys.mic
      ? "missing_usage_description"
      : (!micGranted
        ? "microphone_permission_missing"
        : (!speechAllowed
          ? "speech_permission_missing"
          : (!inputAvailable
            ? "audio_input_unavailable"
            : (!available ? "speech_engine_unavailable" : (!onDevice ? "network_engine_consent_required" : (NSNull() as Any))))))
    return [
      "platform": "macos",
      "micGranted": micGranted,
      "micPermissionStatus": micStatus.rawValue,
      "speechStatus": speechStatus.rawValue,
      "speechAuthorized": speechAllowed,
      "speechAvailable": available,
      "onDeviceAvailable": onDevice,
      "audioInputAvailable": inputAvailable,
      "micUsageKeyPresent": keys.mic,
      "speechUsageKeyPresent": keys.speech,
      "requiresNetworkConsent": available && !onDevice,
      "engine": onDevice ? "macos_speech_on_device" : (available ? "macos_speech_system" : "unavailable"),
      "supportsButtonBargeIn": true,
      "supportsNaturalBargeIn": false,
      "localTtsOnly": true,
      "reason": reason,
    ]
  }

  /// 必须在主线程调用；先麦克风后语音识别串行请求，避免并发弹窗竞态。
  private func speechPermission(request: Bool, result: @escaping FlutterResult) {
    precondition(Thread.isMainThread, "speechPermission must run on main thread")
    if !request {
      result(speechPermissionState(request: false)); return
    }
    let keys = speechUsageKeysPresent()
    if !keys.mic || !keys.speech {
      var state = speechPermissionState(request: false)
      state["requestCompleted"] = false
      state["error"] = "missing_usage_description"
      result(state)
      return
    }

    let requestSpeechStage: () -> Void = {
      if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
        SFSpeechRecognizer.requestAuthorization { status in
          DispatchQueue.main.async {
            var state = self.speechPermissionState(request: false)
            state["requestCompleted"] = true
            state["speechRequestStatus"] = status.rawValue
            result(state)
          }
        }
      } else {
        var state = self.speechPermissionState(request: false)
        state["requestCompleted"] = true
        result(state)
      }
    }

    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
      AVCaptureDevice.requestAccess(for: .audio) { granted in
        DispatchQueue.main.async {
          _ = granted
          requestSpeechStage()
        }
      }
    } else {
      requestSpeechStage()
    }
  }

  private func startSpeech(_ args: [String: Any]) -> [String: Any] {
    installSpeechGuards()
    let sid = (args["sessionId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let safeSid = sid.isEmpty || sid.count > 80 ? UUID().uuidString : sid
    let localeTag = (args["locale"] as? String)?.isEmpty == false ? (args["locale"] as! String) : (Locale.preferredLanguages.first ?? "zh-CN")
    let allowNetwork = args["allowNetwork"] as? Bool == true
    let textOnly = args["textOnly"] as? Bool == true
    let perm = speechPermissionState(request: false)
    guard MozeLaunchParentPolicy.isLaunchdParent() || MozeInstanceScope.isQaIsolated() else {
      return ["ok": false, "code": "launch_parent_untrusted",
              "error": "应用当前未由系统 LaunchServices 启动，已阻止语音识别以防权限崩溃，请从启动台或访达重新打开 Moze"]
    }
    guard perm["micUsageKeyPresent"] as? Bool == true, perm["speechUsageKeyPresent"] as? Bool == true else {
      return ["ok": false, "code": "missing_usage_description",
              "error": "应用包缺少麦克风或语音识别用途说明，已阻止触发系统隐私权限崩溃"]
    }
    guard perm["audioInputAvailable"] as? Bool == true else {
      return ["ok": false, "code": "audio_unavailable", "error": "未检测到可用的麦克风输入设备"]
    }
    guard perm["micGranted"] as? Bool == true else {
      return ["ok": false, "code": "permission_denied", "error": "未授予麦克风权限"]
    }
    guard perm["speechAuthorized"] as? Bool == true else {
      return ["ok": false, "code": "permission_denied", "error": "未授予语音识别权限"]
    }
    guard perm["speechAvailable"] as? Bool == true else {
      return ["ok": false, "code": "engine_unavailable", "error": "本机语音识别服务不可用，请改用文字输入"]
    }
    let onDevice = perm["onDeviceAvailable"] as? Bool == true
    if !onDevice && !allowNetwork {
      return ["ok": false, "code": "network_consent_required",
              "error": "本机离线语音识别不可用；系统识别服务可能联网。请先明确同意，或改用文字输入。"]
    }
    stopSpeechInternal(reason: "replaced", emit: true, stopTts: true)
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeTag)), recognizer.isAvailable else {
      return ["ok": false, "code": "engine_unavailable", "error": "当前语言的语音识别不可用"]
    }
    speechSessionId = safeSid
    speechListening = true
    speechTextOnly = textOnly
    let token = speechGeneration
    speechRecognizer = recognizer
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    request.requiresOnDeviceRecognition = onDevice
    request.taskHint = .dictation
    speechRequest = request
    let engine = AVAudioEngine()
    speechEngine = engine
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      stopSpeechInternal(reason: "audio_unavailable", emit: true, stopTts: false)
      return ["ok": false, "code": "audio_unavailable", "error": "没有可用的麦克风输入"]
    }
    let channelCount = Int(format.channelCount)
    let monoFormat = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false
    )
    var channelPeaks = [Float](repeating: 0, count: channelCount)
    var tapError: NSError?
    let tapInstalled = MozeTryObjC({
      input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
        guard let self, self.speechListening, self.speechSessionId == safeSid, self.speechGeneration == token else { return }
        // >2 声道专业声卡（如 UA Apollo）直接传入会导致 SFSpeechRecognizer 报错，按最响声道降混单声道
        if channelCount > 2, let monoFormat, let source = buffer.floatChannelData,
           let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
           let target = mono.floatChannelData {
          let frames = Int(buffer.frameLength)
          var loudest = 0
          for channel in 0..<channelCount {
            var peak: Float = 0
            for frame in 0..<frames { peak = max(peak, abs(source[channel][frame])) }
            channelPeaks[channel] = max(channelPeaks[channel] * 0.999, peak)
            if channelPeaks[channel] > channelPeaks[loudest] { loudest = channel }
          }
          mono.frameLength = buffer.frameLength
          target[0].update(from: source[loudest], count: frames)
          request.append(mono)
        } else {
          request.append(buffer)
        }
        if let channels = buffer.floatChannelData {
          let frames = Int(buffer.frameLength)
          let channel = channels[0]
          var sum: Float = 0
          for i in 0..<frames { let v = channel[i]; sum += v * v }
          let rms = frames > 0 ? sqrt(sum / Float(frames)) : 0
          let level = max(0.0, min(1.0, Double(rms) * 12.0))
          let now = Date().timeIntervalSince1970
          if now - self.speechLastLevelAt >= 0.08 {
            self.speechLastLevelAt = now
            self.emit(["type": "speech", "sessionId": safeSid, "event": "level", "level": level])
          }
        }
      }
    }, &tapError)
    guard tapInstalled else {
      stopSpeechInternal(reason: "audio_unavailable", emit: true, stopTts: false)
      return ["ok": false, "code": "audio_unavailable", "error": tapError?.localizedDescription ?? "麦克风输入通道不可用"]
    }
    speechTapInstalled = true
    var startSwiftError: Error?
    var startObjCError: NSError?
    let started = MozeTryObjC({
      engine.prepare()
      do {
        try engine.start()
      } catch {
        startSwiftError = error
      }
    }, &startObjCError)
    if !started || startSwiftError != nil {
      stopSpeechInternal(reason: "audio_error", emit: true, stopTts: false)
      return ["ok": false, "code": "audio_error",
              "error": startSwiftError?.localizedDescription ?? startObjCError?.localizedDescription ?? "音频引擎启动失败"]
    }
    speechTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
      DispatchQueue.main.async {
        guard let self, self.speechListening, self.speechSessionId == safeSid, self.speechGeneration == token else { return }
        if let result {
          let text = result.bestTranscription.formattedString
          if result.isFinal {
            self.cleanupSpeechAudio()
            self.emit(["type": "speech", "sessionId": safeSid, "event": "final", "text": text, "textOnly": textOnly])
          } else if !text.isEmpty {
            self.emit(["type": "speech", "sessionId": safeSid, "event": "partial", "text": text])
          }
        } else if error != nil {
          self.emit(["type": "speech", "sessionId": safeSid, "event": "error", "error": "recognition_failed",
                     "recoverable": false])
          self.cleanupSpeechAudio()
        }
      }
    }
    speechRouteObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
      guard let self, self.speechListening || self.speaking else { return }
      self.stopSpeechInternal(reason: "route_changed", emit: true, stopTts: true)
    }
    emit(["type": "speech", "sessionId": safeSid, "event": "ready"])
    return [
      "ok": true, "sessionId": safeSid,
      "engine": onDevice ? "macos_speech_on_device" : "macos_speech_system",
      "onDevice": onDevice, "textOnly": textOnly,
    ]
  }

  private func cleanupSpeechAudio() {
    speechListening = false
    speechGeneration += 1
    if let observer = speechRouteObserver {
      NotificationCenter.default.removeObserver(observer)
      speechRouteObserver = nil
    }
    if let engine = speechEngine {
      if speechTapInstalled { engine.inputNode.removeTap(onBus: 0) }
      speechTapInstalled = false
      engine.stop()
    }
    speechEngine = nil
    speechRequest?.endAudio()
    speechRequest = nil
    speechTask?.cancel()
    speechTask = nil
    speechRecognizer = nil
  }

  private func stopSpeechInternal(reason: String, emit shouldEmit: Bool, stopTts: Bool) {
    let sid = speechSessionId
    let wasActive = sid != nil
    cleanupSpeechAudio()
    if stopTts {
      stopTtsInternal()
      speaking = false
    }
    if shouldEmit && wasActive, let sid {
      emit(["type": "speech", "sessionId": sid, "event": "stopped", "reason": reason])
    }
    speechSessionId = nil
  }

  private func speak(_ args: [String: Any]) -> [String: Any] {
    installSpeechGuards()
    let sid = args["sessionId"] as? String ?? speechSessionId ?? ""
    let text = (args["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return ["ok": false, "code": "empty_text", "error": "没有可朗读内容"] }
    guard let current = speechSessionId, !current.isEmpty, sid == current else {
      return ["ok": false, "code": "stale_session", "error": "语音会话已结束"]
    }
    let localeTag = (args["locale"] as? String)?.isEmpty == false ? (args["locale"] as! String) : (Locale.preferredLanguages.first ?? "zh-CN")
    if synth == nil {
      let s = AVSpeechSynthesizer()
      s.delegate = self
      synth = s
    }
    guard let synth else { return ["ok": false, "code": "tts_unavailable", "error": "系统朗读不可用"] }
    let utterance = AVSpeechUtterance(string: String(text.prefix(4000)))
    guard let voice = AVSpeechSynthesisVoice(language: localeTag)
      ?? AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first ?? "zh-CN")
    else {
      return ["ok": false, "code": "tts_unavailable", "error": "没有本机可用的朗读语音，未上传文本"]
    }
    utterance.voice = voice
    utterance.rate = AVSpeechUtteranceDefaultSpeechRate
    speakingUtterance = utterance
    speakingSessionId = sid
    speaking = true
    synth.stopSpeaking(at: .immediate)
    synth.speak(utterance)
    return ["ok": true, "engine": "macos_avspeech", "sessionId": sid, "local": true]
  }

  private func stopTts() {
    speakingUtterance = nil
    speakingSessionId = nil
    speaking = false
    synth?.stopSpeaking(at: .immediate)
    if let sid = speechSessionId {
      emit(["type": "speech", "sessionId": sid, "event": "speakDone", "interrupted": true])
    }
  }

  private func stopTtsInternal() {
    speakingUtterance = nil
    speakingSessionId = nil
    speaking = false
    synth?.stopSpeaking(at: .immediate)
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
    guard utterance === speakingUtterance, let sid = speakingSessionId else { return }
    emit(["type": "speech", "sessionId": sid, "event": "speakStart"])
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    guard utterance === speakingUtterance, let sid = speakingSessionId else { return }
    speakingUtterance = nil
    speakingSessionId = nil
    speaking = false
    emit(["type": "speech", "sessionId": sid, "event": "speakDone"])
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    guard utterance === speakingUtterance, let sid = speakingSessionId else { return }
    speakingUtterance = nil
    speakingSessionId = nil
    speaking = false
    emit(["type": "speech", "sessionId": sid, "event": "speakDone", "interrupted": true, "cancelled": true])
  }

  private func installSpeechGuards() {
    if speechGuardsInstalled { return }
    speechGuardsInstalled = true
    let workspaceCenter = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.willSleepNotification,
      NSWorkspace.screensDidSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
    ] {
      speechEventObservers.append(
        workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          self?.stopSpeechForSystemInterruption(reason: "lock")
        }
      )
    }
    speechEventObservers.append(
      NotificationCenter.default.addObserver(
        forName: NSApplication.willResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        self?.stopSpeechForSystemInterruption(reason: "background")
      }
    )
    speechEventObservers.append(
      DistributedNotificationCenter.default().addObserver(
        forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
      ) { [weak self] _ in
        self?.stopSpeechForSystemInterruption(reason: "lock")
      }
    )
    let outputListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      DispatchQueue.main.async {
        self?.stopSpeechForSystemInterruption(reason: "route_changed")
      }
    }
    let inputListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      DispatchQueue.main.async {
        self?.stopSpeechForSystemInterruption(reason: "route_changed")
      }
    }
    if AudioObjectAddPropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject),
      &speechOutputDeviceAddress,
      DispatchQueue.main,
      outputListener
    ) == noErr {
      speechOutputDeviceListener = outputListener
    }
    if AudioObjectAddPropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject),
      &speechInputDeviceAddress,
      DispatchQueue.main,
      inputListener
    ) == noErr {
      speechInputDeviceListener = inputListener
    }
  }

  private func stopSpeechForSystemInterruption(reason: String) {
    guard speechListening || speaking || speechSessionId != nil else { return }
    stopSpeechInternal(reason: reason, emit: true, stopTts: true)
  }
}

extension MozeFrontendBridge {
  func armV070ReminderTimer(reminderId: String, dueAtMs: Int64, args: [String: Any], storeFile: URL) {
    v060ArmReminderTimer(reminderId: reminderId, dueAtMs: dueAtMs, args: args, storeFile: storeFile)
  }

  func cancelV070ReminderTimer(_ reminderId: String) {
    macLaunchLock.lock()
    macReminderTimers.removeValue(forKey: reminderId)?.cancel()
    macLaunchLock.unlock()
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["followup:\(reminderId)"])
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["followup:\(reminderId)"])
  }
}
