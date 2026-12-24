import Cocoa
import ApplicationServices
import CryptoKit

struct MozeEditValue {
  let text: String
  let range: NSRange

  static func valid(_ range: NSRange, in text: String) -> Bool {
    let n = text.utf16.count
    guard range.location >= 0, range.length >= 0, range.location <= n,
          range.length <= n - range.location else { return false }
    let string = text as NSString
    for offset in [range.location, NSMaxRange(range)] where offset > 0 && offset < n {
      if (0xdc00...0xdfff).contains(string.character(at: offset)) { return false }
    }
    return true
  }

  var fingerprint: Data {
    var hash = SHA256()
    hash.update(data: Data("\(range.location):\(range.length):".utf8))
    hash.update(data: Data(text.utf8))
    return Data(hash.finalize())
  }

  func replacing(_ event: [String: Any]) -> (NSRange, String, MozeEditValue)? {
    guard let start = event["from"] as? Int, let length = event["length"] as? Int,
          let insert = event["insert"] as? String,
          let selection = event["start"] as? Int, let count = event["count"] as? Int else { return nil }
    let patch = NSRange(location: start, length: length)
    guard Self.valid(patch, in: text), insert.utf8.count <= 24000 else { return nil }
    let result = (text as NSString).replacingCharacters(in: patch, with: insert)
    let range = NSRange(location: selection, length: count)
    guard result.utf8.count <= 24000, Self.valid(range, in: result) else { return nil }
    return (patch, insert, MozeEditValue(text: result, range: range))
  }
}

enum MozeEditWriteMode { case selection, plainValue, unavailable }

protocol MozeEditTarget {
  var app: String { get }
  var protected: Bool { get }
  var focused: Bool { get }
  var writeMode: MozeEditWriteMode { get }
  var canOfferLive: Bool { get }
  func read() -> MozeEditValue?
  func replacePlainValue(_ text: String) -> Bool
  func select(_ range: NSRange) -> Bool
  func replaceSelection(_ text: String) -> Bool
}

extension MozeEditTarget {
  var writeMode: MozeEditWriteMode { .selection }
  var canOfferLive: Bool { false }
  func replacePlainValue(_ text: String) -> Bool { false }
}

// Treat placeholder-only and unreadable fields differently from an empty editor.
enum MozeAXEditorText {
  // Some native/composed editors surface their empty prompt as both AXValue
  // and AXStringForRange without exposing AXPlaceholderValue. Ambiguous prompt
  // phrases must stay out of the synced buffer; live input is still available.
  private static let composerPrompts: Set<String> = [
    "发送消息", "傳送訊息", "发送讯息", "輸入訊息", "输入消息", "给 chatgpt 发消息",
    "ask anything", "ask a question", "send message", "send a message",
    "type a message", "message chatgpt", "質問する", "メッセージを送信", "メッセージを入力",
  ]
  private static func norm(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
      .split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
  }

  static func resolve(length: Int?, rangeText: String?, value: Any?, hints: [String]) -> String? {
    if let length, !(0...24000).contains(length) { return nil }
    let plain = (value as? String) ?? (value as? NSAttributedString)?.string
    let full = rangeText.flatMap { text in
      text.utf16.count == length && text.utf8.count <= 24000 ? text : nil
    }
    if length == 0 { return plain == nil || plain == "" ? "" : nil }
    guard let text = full ?? plain, text.utf8.count <= 24000 else { return nil }
    if let length, text.utf16.count != length { return nil }
    let normalized = norm(text)
    if !normalized.isEmpty && (composerPrompts.contains(normalized) ||
      hints.contains(where: { norm($0) == normalized })) { return nil }
    return text
  }
}

final class MozeAXTarget: MozeEditTarget {
  private let pid: pid_t
  private let element: AXUIElement
  private let windowOnly: Bool
  private let window: AXUIElement?
  let app: String
  private lazy var editorHints = [
    kAXPlaceholderValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute
  ].compactMap { Self.get(element, $0) as? String }

  private static func get(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success else { return nil }
    return value
  }

  private static func ref(_ el: AXUIElement, _ name: String) -> AXUIElement? {
    guard let object = get(el, name), CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
    return (object as! AXUIElement)
  }

  init?(expectedPID: pid_t?) {
    guard let front = NSWorkspace.shared.frontmostApplication,
          expectedPID == nil || front.processIdentifier == expectedPID else { return nil }
    pid = front.processIdentifier
    app = front.localizedName ?? "Mac"
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 0.35)
    window = Self.ref(application, kAXFocusedWindowAttribute)
    let focusedField = Self.ref(application, kAXFocusedUIElementAttribute)
    guard let field = focusedField ?? window else { return nil }
    windowOnly = focusedField == nil
    element = field
    AXUIElementSetMessagingTimeout(field, 0.35)
  }

  var focused: Bool {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 0.35)
    let field = Self.ref(application, kAXFocusedUIElementAttribute)
    if windowOnly {
      if field != nil { return false }
    } else {
      guard let field, CFEqual(element, field) else { return false }
    }
    if let window {
      guard let current = Self.ref(application, kAXFocusedWindowAttribute),
            CFEqual(window, current) else { return false }
    }
    return true
  }

  var protected: Bool {
    let role = Self.get(element, kAXSubroleAttribute) as? String ?? ""
    return role.lowercased().contains("secure") || role.lowercased().contains("password")
      || Self.get(element, "AXProtectedContent") as? Bool == true
  }

  func hit(_ point: CGPoint) -> Bool {
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success else { return false }
    for _ in 0..<5 {
      guard let item = hit else { return false }
      if CFEqual(item, element) { return true }
      hit = Self.ref(item, kAXParentAttribute)
    }
    return false
  }

  private func writable(_ name: String) -> Bool {
    var yes = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(element, name as CFString, &yes) == .success && yes.boolValue
  }

  private var editableRole: String? {
    guard !windowOnly, !protected,
          let role = Self.get(element, kAXRoleAttribute) as? String,
          ["AXTextField", "AXTextArea", "AXComboBox"].contains(role),
          Self.get(element, kAXEnabledAttribute) as? Bool != false else { return nil }
    return role
  }

  var canOfferLive: Bool {
    guard editableRole != nil else { return false }
    return writable(kAXValueAttribute) || writable(kAXSelectedTextAttribute)
      || (Self.get(element, "AXEditable") as? Bool == true)
  }

  var writeMode: MozeEditWriteMode {
    guard let role = editableRole, writable(kAXSelectedTextRangeAttribute) else { return .unavailable }
    if writable(kAXSelectedTextAttribute) { return .selection }
    // Never replace the whole AX value of a textarea/contenteditable where
    // typing has rich spans or attachment semantics.
    if role == "AXTextField", writable(kAXValueAttribute) { return .plainValue }
    return .unavailable
  }

  func read() -> MozeEditValue? {
    guard editableRole != nil,
          let raw = Self.get(element, kAXSelectedTextRangeAttribute),
          CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    let length = Self.get(element, kAXNumberOfCharactersAttribute) as? Int
    if let length, !(0...24000).contains(length) { return nil }
    var range = CFRange()
    guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
    var rangeText: String?
    if let length, length > 0 {
      var full = CFRange(location: 0, length: length)
      if let p = AXValueCreate(.cfRange, &full) {
        var answer: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, p, &answer) == .success {
          rangeText = answer as? String
        }
      }
    }
    let value = rangeText?.utf16.count == length && rangeText != nil ? nil : Self.get(element, kAXValueAttribute)
    guard let text = MozeAXEditorText.resolve(length: length, rangeText: rangeText,
                                              value: value, hints: editorHints) else { return nil }
    let selection = NSRange(location: range.location, length: range.length)
    guard MozeEditValue.valid(selection, in: text) else { return nil }
    return MozeEditValue(text: text, range: selection)
  }

  func replacePlainValue(_ text: String) -> Bool {
    writeMode == .plainValue && AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString) == .success
  }

  func select(_ range: NSRange) -> Bool {
    var r = CFRange(location: range.location, length: range.length)
    guard let value = AXValueCreate(.cfRange, &r) else { return false }
    return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
  }

  func replaceSelection(_ text: String) -> Bool {
    AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
  }
}

// The desktop server serializes all input. Retain only the target and a digest between requests.
final class MozeRemoteEditor {
  private var target: MozeEditTarget?
  private var token = ""
  private var seq = 0
  var currentSeq: Int { seq }
  private var fingerprint: Data?
  private var secure = false
  private var mirrorsText = false
  private var observed: (revision: String, fingerprint: Data)?

  func open(_ field: MozeEditTarget?, automatic: Bool) -> [String: Any] {
    guard let field, field.focused else { return ["mode": "unavailable"] }
    let hidden = field.protected
    let value = hidden || field.writeMode == .unavailable ? nil : field.read()
    guard field.focused, field.protected == hidden else { return ["mode": "unavailable"] }
    if automatic && value == nil && (hidden || !field.canOfferLive) { return ["mode": "unavailable"] }
    target = field
    secure = hidden
    token = UUID().uuidString
    seq = 0
    fingerprint = value?.fingerprint
    mirrorsText = value != nil
    observed = nil
    var result: [String: Any] = ["mode": "live", "target": token, "app": field.app, "secure": hidden]
    if !hidden && value == nil { result["reason"] = "text_unavailable" }
    if let v = value {
      result["mode"] = "sync"
      result["canReadBack"] = true
      result["text"] = v.text
      result["start"] = v.range.location
      result["count"] = v.range.length
    }
    return result
  }

  // A read must not advance the write sequence or silently rebase an
  // already queued phone edit. Only an adopted snapshot can be its base.
  func snapshot(_ event: [String: Any]) -> [String: Any]? {
    guard mirrorsText, !secure, let field = target,
          event["target"] as? String == token, event["seq"] as? Int == seq,
          field.focused, !field.protected, let value = field.read(),
          field.focused, !field.protected else { return nil }
    let digest = value.fingerprint
    if observed?.fingerprint != digest {
      observed = (UUID().uuidString, digest)
    }
    return ["target": token, "seq": seq, "text": value.text, "start": value.range.location,
            "count": value.range.length, "revision": observed!.revision]
  }

  private func matchesBase(_ event: [String: Any], _ value: MozeEditValue) -> Bool {
    if let revision = event["revision"] as? String {
      return observed?.revision == revision && observed?.fingerprint == value.fingerprint
    }
    return fingerprint == value.fingerprint
  }

  var stillFocused: Bool { target?.focused == true && target?.protected == secure }

  func accepts(_ event: [String: Any]) -> Bool {
    guard let field = target, event["target"] as? String == token,
          event["seq"] as? Int == seq + 1, field.focused, field.protected == secure else { return false }
    seq += 1
    if event["checkValue"] as? Bool == true {
      guard !secure, let current = field.read(), matchesBase(event, current), field.focused, !field.protected else { return false }
    }
    if secure && (event["type"] as? String == "paste" || ((event["text"] as? String)?.utf16.count ?? 0) > 20) { return false }
    return true
  }

  // Some accessibility providers acknowledge the mutation before publishing
  // their new value. Re-read briefly. Never replay a write or accept different
  // non-stale text: it may be a local edit on the Mac.
  private func verify(
    _ field: MozeEditTarget, text: String, stale: String,
    range: NSRange? = nil
  ) -> MozeEditValue? {
    for millis in [0, 12, 30] {
      if millis > 0 { Thread.sleep(forTimeInterval: Double(millis) / 1000) }
      guard field.focused, !field.protected else { return nil }
      guard let snapshot = field.read() else { continue }
      if snapshot.text.utf8.elementsEqual(text.utf8) {
        if range == nil || snapshot.range == range {
          return field.focused && !field.protected ? snapshot : nil
        }
      } else if !snapshot.text.utf8.elementsEqual(stale.utf8) {
        return nil
      }
    }
    return nil
  }

  func edit(_ event: [String: Any]) -> Bool {
    guard accepts(event), let field = target, !secure,
          let before = field.read(), matchesBase(event, before),
          let (patch, insert, after) = before.replacing(event), field.focused else { return false }
    let mode = field.writeMode
    guard mode != .unavailable else { return false }
    fingerprint = nil
    observed = nil
    var current = before
    if patch.length > 0 || !insert.isEmpty {
      switch mode {
      case .selection:
        if patch != before.range && !field.select(patch) { return false }
        guard verify(field, text: before.text, stale: before.text, range: patch) != nil,
              field.focused, !field.protected, field.replaceSelection(insert) else { return false }
      case .plainValue:
        guard verify(field, text: before.text, stale: before.text, range: before.range) != nil,
              field.focused, !field.protected, field.replacePlainValue(after.text) else { return false }
      case .unavailable:
        return false
      }
      guard let actual = verify(field, text: after.text, stale: before.text) else { return false }
      current = actual
    }
    if current.range != after.range {
      guard field.focused, !field.protected, field.select(after.range) else { return false }
    }
    guard let check = verify(field, text: after.text, stale: after.text, range: after.range),
          check.fingerprint == after.fingerprint else { return false }
    fingerprint = check.fingerprint
    return true
  }
}

final class MozePasteboard {
  private let board: NSPasteboard
  private var original: [NSPasteboardItem]?
  private var stamp = -1
  init(_ board: NSPasteboard = .general) { self.board = board }

  private func snapshot() -> [NSPasteboardItem]? {
    var bytes = 0
    var items = [NSPasteboardItem]()
    guard let sources = board.pasteboardItems else { return (board.types ?? []).isEmpty ? [] : nil }
    for source in sources {
      let item = NSPasteboardItem()
      guard !source.types.isEmpty else { return nil }
      for type in source.types {
        guard let data = source.data(forType: type) else { return nil }
        bytes += data.count
        guard bytes <= 32 * 1024 * 1024, item.setData(data, forType: type) else { return nil }
      }
      items.append(item)
    }
    return items
  }

  func stage(_ text: String) -> Int? {
    let change = board.changeCount
    if change != stamp || original == nil {
      guard let copy = snapshot(), change == board.changeCount else { return nil }
      original = copy
    }
    board.clearContents()
    let ok = board.setString(text, forType: .string)
    stamp = board.changeCount
    if !ok { restore(stamp); return nil }
    return stamp
  }

  func restore(_ change: Int) {
    guard change == stamp, let items = original else { return }
    original = nil
    guard board.changeCount == change else { return }
    board.clearContents()
    if !items.isEmpty { board.writeObjects(items) }
  }
}
