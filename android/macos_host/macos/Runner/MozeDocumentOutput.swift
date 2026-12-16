import AppKit
import CoreText
import Foundation

private func documentFailure(_ message: String) -> NSError {
  NSError(domain: "app.moze.documents", code: 501, userInfo: [NSLocalizedDescriptionKey: message])
}

/// No HTML, web view, URL resolution or attached files. Code fences, indentation
/// and LaTeX delimiters are kept intact in all three formats.
enum MozeDocumentOutput {
  static func save(_ args: [String: Any], transcript: (String) throws -> Data,
                   persist: (Data, String) throws -> URL,
                   reveal: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) throws -> [String: Any] {
    guard args["workspace"] as? String == "local",
          let format = args["format"] as? String, ["md", "txt", "pdf"].contains(format) else {
      throw documentFailure("导出格式或工作区已变化。")
    }
    let body: String
    let conversation = args["threadId"] != nil
    if conversation {
      guard args["body"] == nil, let id = args["threadId"] as? String,
            id.range(of: #"^[a-zA-Z0-9_-]{1,128}\z"#, options: .regularExpression) != nil else {
        throw documentFailure("请重新选择会话。")
      }
      let data = try transcript(id)
      guard data.count <= 4_194_304, let source = String(data: data, encoding: .utf8),
            source.hasPrefix("# ") else { throw documentFailure("会话为空、过大或读取失败。") }
      body = source
    } else {
      guard let text = args["body"] as? String, text.hasPrefix("# "),
            text.utf8.count <= 4_194_304 else { throw documentFailure("任务内容为空或超过 4 MiB。") }
      body = text
    }
    let bytes: Data
    switch format {
    case "pdf": bytes = try pdf(body)
    case "txt": bytes = Data(lines(body).map { $0.text }.joined(separator: "\n").utf8)
    default: bytes = Data(body.utf8)
    }
    let name = "Moze-\(conversation ? "Chat" : "Task")-\(Int(Date().timeIntervalSince1970)).\(format)"
    let file = try persist(bytes, name)
    DispatchQueue.main.async { reveal(file) }
    return ["ok": true, "name": file.lastPathComponent, "bytes": bytes.count, "shared": false]
  }

  struct Line {
    let text: String
    let level: Int
  }

  static func lines(_ source: String) -> [Line] {
    var fence: (Character, Int)?
    return source.replacingOccurrences(of: "\r\n", with: "\n")
      .components(separatedBy: "\n").map { row in
        let left = row.drop(while: { $0 == " " })
        if let (mark, count) = fence {
          if left.prefix(while: { $0 == mark }).count >= count &&
              left.drop(while: { $0 == mark }).allSatisfy({ $0.isWhitespace }) { fence = nil }
          return Line(text: row, level: -1)
        }
        if let first = left.first, first == "`" || first == "~" {
          let n = left.prefix(while: { $0 == first }).count
          if n >= 3 { fence = (first, n); return Line(text: row, level: -1) }
        }
        if row.hasPrefix("# ") { return Line(text: String(row.dropFirst(2)), level: 1) }
        if row.hasPrefix("## ") { return Line(text: String(row.dropFirst(3)), level: 2) }
        if row.hasPrefix("**"), row.hasSuffix(":**"), row.count >= 5 {
          return Line(text: String(row.dropFirst(2).dropLast(2)), level: 2)
        }
        return Line(text: row, level: 0)
      }
  }

  static func pdf(_ source: String) throws -> Data {
    guard source.utf8.count <= 1_048_576,
          source.utf8.lazy.filter({ $0 == 10 }).prefix(30_001).count <= 30_000 else {
      throw documentFailure("内容过长，请使用 Markdown 或纯文本。")
    }
    let result = NSMutableData()
    var page = CGRect(x: 0, y: 0, width: 595, height: 842)
    let textArea = page.insetBy(dx: 44, dy: 48)
    let attributes: [Int: NSFont] = [
      1: NSFont.systemFont(ofSize: 19, weight: .bold),
      2: NSFont.systemFont(ofSize: 12, weight: .semibold),
      -1: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
      0: NSFont.systemFont(ofSize: 11)
    ]
    let text = NSMutableAttributedString(string: "")
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 2
    paragraph.lineBreakMode = .byCharWrapping
    for line in lines(source) {
      text.append(NSAttributedString(string: line.text + "\n", attributes: [
        .font: attributes[line.level]!, .paragraphStyle: paragraph,
        .foregroundColor: line.level == 2 ? NSColor(calibratedWhite: 0.26, alpha: 1) : NSColor.black
      ]))
    }
    let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
    guard let consumer = CGDataConsumer(data: result as CFMutableData),
          let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
      throw documentFailure("无法创建 PDF。")
    }
    let path = CGPath(rect: textArea, transform: nil)
    var start = 0
    var index = 0
    while start < text.length {
      let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: 0), path, nil)
      let visible = CTFrameGetVisibleStringRange(frame)
      index += 1
      guard visible.location == start, visible.length > 0, index <= 500 else {
        context.closePDF()
        throw documentFailure("PDF 无法完整分页，请使用 Markdown 或纯文本。")
      }
      context.beginPDFPage(nil)
      context.textMatrix = .identity
      CTFrameDraw(frame, context)
      context.textPosition = CGPoint(x: 44, y: 24)
      let footer = NSAttributedString(string: "Moze  ·  \(index)", attributes:
          [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.darkGray])
      CTLineDraw(CTLineCreateWithAttributedString(footer), context)
      context.endPDFPage()
      start += visible.length
    }
    context.closePDF()
    return result as Data
  }
}

/// The restore sheet is shared between Flutter engines. An older preview can
/// never restore a newer selection, even if two windows submit concurrently.
final class MozeBackupVisit {
  struct Attempt { let file: URL; fileprivate let generation: UUID }
  private let lock = NSLock()
  private var visit = UUID()
  private var selected: URL?
  private var verified: (String, String, TimeInterval)?
  private let clock: () -> TimeInterval
  init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

  func beginSelection() -> UUID {
    lock.lock(); defer { lock.unlock() }
    verified = nil; selected = nil; visit = UUID()
    return visit
  }

  func select(_ file: URL, generation: UUID) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard visit == generation, selected == nil, file.isFileURL else { return false }
    selected = file
    return true
  }

  func beginPreview() throws -> Attempt {
    lock.lock(); defer { lock.unlock() }
    verified = nil
    guard let file = selected else { throw documentFailure("请重新选择备份文件。") }
    visit = UUID()
    return Attempt(file: file, generation: visit)
  }

  func finishPreview(_ attempt: Attempt, response: [String: Any]) throws -> [String: Any] {
    lock.lock(); defer { lock.unlock() }
    guard visit == attempt.generation, selected == attempt.file, verified == nil,
          let id = response["id"] as? String, UUID(uuidString: id) != nil,
          let summary = response["summary"] as? [String: Any],
          summary["format"] as? String == "openmaus.workspace-backup",
          let version = summary["version"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
          version.doubleValue == 1 else { throw documentFailure("迁移包已变化或版本不受支持。") }
    var preview: [String: Any] = [:]
    for field in ["files", "directories", "bytes", "bots", "groups", "threads", "messages"] {
      guard let n = summary[field] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            n.doubleValue.isFinite, n.int64Value >= 0, Double(n.int64Value) == n.doubleValue else {
        throw documentFailure("迁移包摘要无效。")
      }
      preview[field] = n.int64Value
    }
    let token = UUID().uuidString
    verified = (id, token, clock())
    preview["previewNonce"] = token
    return preview
  }

  func consume(_ args: [String: Any]) throws -> String {
    lock.lock(); defer { lock.unlock() }
    guard let (id, token, timestamp) = verified, let confirm = args["confirmed"] as? NSNumber,
          CFGetTypeID(confirm) == CFBooleanGetTypeID(), confirm.boolValue,
          args["previewNonce"] as? String == token, (0..<300).contains(clock() - timestamp) else {
      throw documentFailure("请重新核验备份并确认恢复。")
    }
    verified = nil
    selected = nil
    visit = UUID()
    return id
  }

  static func receipt(_ response: [String: Any], expected: String) throws -> [String: Any] {
    guard response["restoreId"] as? String == expected, response["restartRequired"] as? Bool == true else {
      throw documentFailure("恢复请求状态待核实。请刷新本机备份状态。")
    }
    return ["verified": true, "restarting": response["restarting"] as? Bool == true]
  }
}
