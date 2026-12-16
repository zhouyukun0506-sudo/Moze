import Cocoa

private final class Field: MozeEditTarget {
  var app = "Fixture"
  var protected = false
  var focused = true
  var value = MozeEditValue(text: "a😄中", range: NSRange(location: 3, length: 1))
  var reads = 0
  var writes = 0
  var ignore = false
  var writeMode = MozeEditWriteMode.selection
  var canOfferLive = false
  var staleOnce: MozeEditValue?
  var delayRefresh = false
  var writesWhole = 0
  var interruptedText: String?
  func read() -> MozeEditValue? {
    precondition(!protected)
    reads += 1
    if let staleOnce { self.staleOnce = nil; return staleOnce }
    return value
  }
  func select(_ range: NSRange) -> Bool {
    value = MozeEditValue(text: value.text, range: range)
    return true
  }
  func replaceSelection(_ text: String) -> Bool {
    writes += 1
    if !ignore {
      let prior = value
      let result = (value.text as NSString).replacingCharacters(in: value.range, with: text)
      value = MozeEditValue(text: interruptedText ?? result, range: NSRange(location: value.range.location + text.utf16.count, length: 0))
      if delayRefresh { staleOnce = prior }
    }
    return true
  }
  func replacePlainValue(_ text: String) -> Bool {
    writesWhole += 1
    value = MozeEditValue(text: text, range: NSRange(location: text.utf16.count, length: 0))
    return true
  }
}

@main enum Test {
  static func main() {
    let editor = MozeRemoteEditor()
    let field = Field()
    let reply = editor.open(field, automatic: true)
    precondition(reply["text"] as? String == "a😄中" && reply["start"] as? Int == 3)
    var event: [String: Any] = ["target": reply["target"]!, "seq": 1, "from": 1, "length": 2,
                                "insert": "好", "start": 2, "count": 0]
    precondition(editor.edit(event) && field.value.text == "a好中")
    precondition(!editor.edit(event) && field.writes == 1)
    event["seq"] = 3
    precondition(!editor.edit(event))
    event["seq"] = 2
    field.focused = false
    precondition(!editor.edit(event))
    field.focused = true
    _ = field.select(NSRange(location: 0, length: 0))
    precondition(!editor.edit(event) && field.writes == 1)
    event["target"] = editor.open(field, automatic: false)["target"]
    event["seq"] = 1
    field.value = MozeEditValue(text: "abc", range: field.value.range)
    precondition(!editor.edit(event) && field.writes == 1)
    event["target"] = editor.open(field, automatic: false)["target"]
    field.ignore = true
    precondition(!editor.edit(event))
    let reads = field.reads
    field.protected = true
    precondition(editor.open(field, automatic: true)["mode"] as? String == "unavailable")
    let password = editor.open(field, automatic: false)
    precondition(password["text"] == nil && password["secure"] as? Bool == true && field.reads == reads)
    precondition(!editor.accepts(["target": password["target"]!, "seq": 1, "type": "paste"]))
    precondition(!MozeEditValue.valid(NSRange(location: 2, length: 0), in: "a😄"))
    precondition(!MozeEditValue.valid(NSRange(location: Int.max, length: Int.max), in: "hello"))
    field.protected = false
    field.ignore = false
    field.value = MozeEditValue(text: "", range: NSRange(location: 0, length: 0))
    let token = editor.open(field, automatic: true)["target"]!
    for i in 1...200 {
      let typing = i <= 100
      let pos = typing ? i - 1 : 200 - i
      precondition(editor.edit(["target": token, "seq": i, "from": pos, "length": typing ? 0 : 1,
                                "insert": typing ? "你" : "", "start": typing ? i : pos, "count": 0]))
    }
    precondition(field.value.text.isEmpty)
    // Current text comes from the actual AX range, not the prompt or only AXValue.
    precondition(MozeAXEditorText.resolve(length: 3, rangeText: "在😄", value: "Type here", hints: ["Type here"]) == "在😄")
    precondition(MozeAXEditorText.resolve(length: 2, rangeText: nil, value: NSAttributedString(string: "正文"), hints: ["提示"]) == "正文")
    precondition(MozeAXEditorText.resolve(length: nil, rangeText: nil, value: "Type here", hints: ["Type here"]) == nil)
    precondition(MozeAXEditorText.resolve(length: 3, rangeText: "短", value: "Type here", hints: ["Type here"]) == nil)
    precondition(MozeAXEditorText.resolve(length: 0, rangeText: nil, value: "提示", hints: ["提示"]) == nil)
    precondition(MozeAXEditorText.resolve(length: 0, rangeText: nil, value: "意外正文", hints: ["提示"]) == nil)

    // The supplied screenshot showed an empty Chinese composer whose
    // "发送消息" prompt escaped even when AXPlaceholderValue was absent.
    precondition(MozeAXEditorText.resolve(length: nil, rangeText: nil, value: "发送消息", hints: []) == nil)
    precondition(MozeAXEditorText.resolve(length: 4, rangeText: "发送消息", value: nil, hints: []) == nil)
    precondition(MozeAXEditorText.resolve(length: 12, rangeText: "Rich caption", value: nil, hints: ["Rich caption"]) == nil)
    precondition(MozeAXEditorText.resolve(length: nil, rangeText: nil, value: " Ask anything… ", hints: []) == nil)
    precondition(MozeAXEditorText.resolve(length: 5, rangeText: "发送消息吧", value: nil, hints: ["发送消息"]) == "发送消息吧")
    precondition(MozeAXEditorText.resolve(length: 0, rangeText: nil, value: "", hints: ["发送消息"]) == "")

    let stagger = Field()
    stagger.delayRefresh = true
    let open = editor.open(stagger, automatic: true)
    let insert: [String: Any] = ["target": open["target"]!, "seq": 1, "from": 3, "length": 1, "insert": "好",
                                 "start": 4, "count": 0]
    precondition(editor.edit(insert) && stagger.value.text == "a😄好" && stagger.writes == 1)
    stagger.interruptedText = "并发修改"
    var superseded = insert
    superseded["target"] = editor.open(stagger, automatic: true)["target"]
    precondition(!editor.edit(superseded) && stagger.value.text == "并发修改" && stagger.writes == 2)
    precondition(!editor.edit(superseded) && stagger.writes == 2)

    let plain = Field()
    plain.writeMode = .plainValue
    var whole = insert
    whole["target"] = editor.open(plain, automatic: true)["target"]
    precondition(editor.edit(whole) && plain.value.text == "a😄好")
    precondition(plain.writesWhole == 1 && plain.writes == 0)

    let live = Field()
    live.writeMode = .unavailable
    live.canOfferLive = true
    let fallback = editor.open(live, automatic: true)
    precondition(fallback["mode"] as? String == "live" && fallback["reason"] as? String == "text_unavailable")
    precondition(fallback["text"] == nil && live.reads == 0 && live.writes == 0)
    live.focused = false
    precondition(!editor.accepts(["target": fallback["target"]!, "seq": 1, "type": "text", "text": "不会发错框"]))
    live.focused = true
    live.protected = true
    precondition(editor.open(live, automatic: true)["mode"] as? String == "unavailable")
    precondition(live.reads == 0)

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let first = NSPasteboardItem()
    let second = NSPasteboardItem()
    first.setString("测试", forType: .string)
    first.setData(Data([1, 2, 3]), forType: .png)
    second.setString("file:///tmp/fixture", forType: .fileURL)
    board.clearContents()
    precondition(board.writeObjects([first,second]))
    let paste = MozePasteboard(board)
    let a = paste.stage("a")!
    let b = paste.stage("b")!
    paste.restore(a)
    precondition(board.string(forType: .string) == "b")
    paste.restore(b)
    precondition(board.pasteboardItems?.count == 2)
    precondition(board.data(forType: .png) == Data([1,2,3]))
    precondition(board.pasteboardItems?.last?.string(forType: .fileURL) == "file:///tmp/fixture")
    let c = paste.stage("c")!
    board.clearContents()
    board.setString("new", forType: .string)
    paste.restore(c)
    precondition(board.string(forType: .string) == "new")
    print("Editor guard, actual AX text, guarded live mode, delayed snapshots, plain-value edits, 200 edits and isolated pasteboard passed")
  }
}
