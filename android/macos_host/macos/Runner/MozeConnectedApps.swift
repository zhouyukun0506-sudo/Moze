import Foundation
import CoreFoundation

/// Owner-only, endpoint-specific loopback RPC; paths and verbs are never supplied by Dart.
enum MozeConnectedApps {
  struct Plan {
    let method: String
    let path: String
    let body: [String: Any]?
    let browser: String?
    let project: String?
  }
  private static let capabilities = (try! JSONSerialization.jsonObject(with: Data(mozeConnectedAppPolicy.utf8))) as! [String:[String:Any]]
  private static let id = "[A-Za-z0-9][A-Za-z0-9_-]{0,127}"
  private static let server = "[a-z][a-z0-9_-]{0,31}"
  private static func match(_ pattern: String, _ value: String) -> Bool {
    return value.range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil
  }
  private static func text(_ value: Any, _ max: Int) -> Bool {
    guard let value = value as? String else { return false }
    return value.utf16.count <= max && !value.contains("\0")
  }
  private static func web(_ value: Any) -> URLComponents? {
    guard text(value, 16000), let value = value as? String, let u = URLComponents(string:value),
          let host = u.host, !host.isEmpty, u.user == nil, u.password == nil,
          let scheme = u.scheme, ["http","https"].contains(scheme) else { return nil }
    return u
  }
  private static func valid(_ type: String, _ v: Any) -> Bool {
    switch type {
    case "text":return text(v,512)
    case "key":return text(v,4096)
    case "transport":return ["http","sse"].contains(v as? String ?? "")
    case "budget":return (v as? NSNumber).map{CFGetTypeID($0) != CFBooleanGetTypeID() && (0...2000000).contains($0.intValue) && Double($0.intValue)==$0.doubleValue} == true
    case "secret":return text(v,4096) || trueValue(v)
    case "headers","env":
      guard let entries=v as? [String:Any], entries.count <= 48 else {return false}
      let pattern = type=="headers" ? "[A-Za-z0-9_-]{1,128}" : "[A-Za-z_][A-Za-z0-9_]{0,127}"
      return entries.allSatisfy{ name,value in
        match(pattern,name) && !["__proto__","constructor","prototype"].contains(name) &&
          (trueValue(value) || text(value,16384) && (type != "headers" || !((value as? String) ?? "").contains(where:{$0=="\r" || $0=="\n"})))
      }
    case "import":
      guard text(v,96000), let value=v as? String,
            let fields=(try? JSONSerialization.jsonObject(with:Data(value.utf8))) as? [String:Any] else {return false}
      return !fields.isEmpty
    case "bool":return (v as? NSNumber).map{ CFGetTypeID($0) == CFBooleanGetTypeID() } == true
    case "port":guard let x = v as? NSNumber, CFGetTypeID(x) != CFBooleanGetTypeID() else { return false }
      return (1...65535).contains(x.intValue) && Double(x.intValue) == x.doubleValue
    case "server":return (v as? String).map{match(server,$0)} == true
    case "mail":return (v as? String).map{match("[A-Za-z0-9_.+-]{1,180}@[A-Za-z0-9.-]{1,130}",$0)} == true
    case "security":return ["tls","starttls"].contains(v as? String ?? "")
    case "url":return web(v) != nil
    case "list":guard let items = v as? [Any], items.count <= 128 else {return false}
      return items.allSatisfy{text($0,512)}
    case "mcpNames":guard let items = v as? [String], items.count <= 128 else {return false}
      return items.allSatisfy{match(server,$0)}
    case "accounts":guard let items = v as? [String:[String]], items.count <= 512 else {return false}
      return items.allSatisfy{match(id,$0.key) && $0.value.count <= 128 && $0.value.allSatisfy{text($0,128)}}
    case "scopes", "tools":guard let items = v as? [String:Any], items.count <= 512 else {return false}
      return items.allSatisfy { key, value in
        guard match(id,key) else {return false}
        if type == "scopes" { return ["read","write"].contains(value as? String ?? "") }
        guard let row = value as? [String:Any], row.count == 1, let selected = row["tools"] else {return false}
        if (selected as? String) == "*" {return true}
        guard let list = selected as? [Any], list.count <= 1_000 else {return false}
        return list.allSatisfy{text($0,180)}
      }
    default:return false
    }
  }
  private static func trueValue(_ value: Any) -> Bool {
    guard let value = value as? NSNumber, CFGetTypeID(value)==CFBooleanGetTypeID() else {return false}
    return value.boolValue
  }
  static func keeping(_ body: [String:Any]) -> Bool {
    ["headers","env"].contains{(body[$0] as? [String:Any])?.values.contains(where:trueValue) == true} ||
      (body["oauth"] as? [String:Any])?["clientSecret"].map(trueValue) == true
  }
  static func sameTarget(_ body: [String:Any], _ before: [String:Any]) -> Bool {
    if let url=body["url"] as? String {
      return url==before["url"] as? String && (body["type"] as? String ?? "http")==(before["type"] as? String ?? "http")
    }
    return body["command"] as? String == before["command"] as? String &&
      (body["args"] as? [String] ?? [])==(before["args"] as? [String] ?? [])
  }
  static func plan(_ op: String, _ json: String) -> Plan? {
    guard json.utf8.count <= 120_000, let spec = capabilities[op],
          let args = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String:Any],
          let method = spec["method"] as? String, var path = spec["path"] as? String,
          let params = spec["parameters"] as? [String:String], let keys = spec["input"] as? [String:String],
          var body = spec["constants"] as? [String:Any],
          args.keys.allSatisfy({params[$0] != nil || keys[$0] != nil}) else {return nil}
    for (k, pattern) in params {
      guard let v = args[k] as? String, match(pattern,v) else {return nil}
      path = path.replacingOccurrences(of:"{\(k)}",with:v)
    }
    for (name,type) in keys {
      guard let value = args[name] else {continue}
      guard valid(type,value) else {return nil}
      let fields = name.split(separator:".",maxSplits:1).map(String.init)
      if fields.count == 2 {
        var child = body[fields[0]] as? [String:Any] ?? [:]
        child[fields[1]] = value
        body[fields[0]] = child
      } else { body[name] = value }
    }
    if op=="mcpAdd" || op=="mcpEdit" {
      let http=body["url"] != nil, local=body["command"] != nil
      guard http != local, !(http && body["env"] != nil), !(local && (body["headers"] != nil || body["oauth"] != nil)) else {return nil}
      if op=="mcpAdd"{body["enabled"]=false}
    }
    return Plan(method:method,path:path,body:["GET","DELETE"].contains(method) ? nil : body,
                browser:spec["browser"] as? String,project:spec["project"] as? String)
  }
  static func external(_ value: [String:Any], _ plan: Plan, serverPort: Int) -> URL? {
    let link: Any?
    switch plan.browser {
    case "url":link=value["url"]
    case "verificationUrl":link=value["verificationUrl"]
    case "auth.authorizationUrl":link=(value["auth"] as? [String:Any])?["authorizationUrl"]
    default:return nil
    }
    guard let link, let url = web(link) else {return nil}
    if plan.browser == "verificationUrl", (url.scheme != "https" || url.host != "github.com") {return nil}
    if url.scheme == "https" {return url.url}
    let loopback = ["127.0.0.1","localhost","::1","[::1]"].contains(url.host ?? "")
    guard plan.browser == "auth.authorizationUrl", url.scheme == "http",
          loopback, let port = url.port, (1...65535).contains(port), port != serverPort else {return nil}
    return url.url
  }
  private static func pick(_ row: [String:Any], _ keys: String) -> [String:Any] {
    return row.filter{keys.split(separator:" ").contains(Substring($0.key))}
  }
  private static func bot(_ row: [String:Any]) -> [String:Any] {
    pick(row, "id name title hidden composio connectorScopes connectorTools mcpServers modelSelection")
  }
  private static func clean(_ value: Any) -> Any {
    if let row = value as? [String:Any] {
      return row.filter {
        if $0.key == "url", row["name"] is String,
           ["http","sse","streamable-http"].contains(row["type"] as? String ?? ""), let url = web($0.value) {
          return url.query == nil
        }
        return !["token","apikey","key","password","smtppassword","headers","env","error","message","authorizationurl","verificationurl","url"].contains($0.key.lowercased())
      }.mapValues(clean)
    }
    if let rows = value as? [Any] {return rows.map(clean)}
    return value
  }
  static func project(_ data: [String:Any], _ plan: Plan) -> [String:Any] {
    var result = data
    switch plan.project {
    case "config":
      result = data.filter{["composio","treg","postiz","features"].contains($0.key)}.compactMapValues{ x in
        (x as? [String:Any]).map{pick($0,"configured mode included claudeUserMcp claudeUserSkills")}
      }
    case "bots":result = ["bots":(data["bots"] as? [[String:Any]] ?? []).map(bot)]
    case "bot":result = ["bot":bot(data["bot"] as? [String:Any] ?? [:])]
    default:break
    }
    return clean(result) as? [String:Any] ?? [:]
  }
  static func reply(_ status: Int, _ data: [String:Any], _ plan: Plan) -> [String:Any] {
    if (200..<300).contains(status) {
      return ["ok":true,"data":project(data,plan)]
    }
    let code = data["code"] as? String
    let fallback = [401:"denied",403:"denied",404:"not_found",409:"conflict"][status] ?? "failed"
    return ["ok":false,"status":status,"code":code.flatMap{match(id,$0) ? $0 : nil} ?? fallback]
  }
}
