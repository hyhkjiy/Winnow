import Foundation

enum BosunWorkSource {
  static func load(home: URL, history query: WorkHistoryQuery? = nil) throws -> [WorkItem] {
    try snapshot(home: home, history: query).items
  }

  static func snapshot(home: URL, history query: WorkHistoryQuery? = nil) throws
    -> WorkSourceSnapshot
  {
    let dataDirectory = home.appendingPathComponent("Library/Application Support/Bosun")
    let registry = dataDirectory.appendingPathComponent("state.json")
    guard FileManager.default.fileExists(atPath: registry.path) else {
      return WorkSourceSnapshot(items: [])
    }
    let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: registry))
    guard state.schemaVersion == 2 else {
      return WorkSourceSnapshot(items: [], warnings: ["不支持的注册表版本"])
    }
    var seen = Set<String>()
    var items: [WorkItem] = []
    var warnings: [String] = []
    let dates = ISO8601DateFormatter()
    let fractionalDates = ISO8601DateFormatter()
    fractionalDates.formatOptions.insert(.withFractionalSeconds)
    for project in state.projects {
      let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, project.path.hasPrefix("/") else { continue }
      let email = project.gitUser?.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let path = URL(fileURLWithPath: project.path).standardizedFileURL
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { continue }
      let root = project.repoRoot.flatMap { $0.isEmpty ? nil : $0 } ?? project.path
      guard root.hasPrefix("/") else { continue }
      let repository = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
      guard FileManager.default.fileExists(atPath: repository.path, isDirectory: &isDirectory),
        isDirectory.boolValue, seen.insert(repository.path).inserted
      else { continue }
      let checkout = checkoutName(repository)
      let ledger = dataDirectory.appendingPathComponent("ledger/\(checkout)")
      let tasks = ledger.appendingPathComponent(".taskboard/tasks")
      var reasons = Set<String>()
      if email.isEmpty { reasons.insert("无法确认本人身份") }
      let files: [URL]
      if let query, !query.projectOnly, query.term.hasPrefix("T-"),
        query.term.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
      {
        let exact = tasks.appendingPathComponent(query.term + ".yaml")
        files = FileManager.default.fileExists(atPath: exact.path) ? [exact] : []
      } else {
        guard
          let listed = try? FileManager.default.contentsOfDirectory(
            at: tasks, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        else {
          if query != nil { reasons.insert("任务快照不可用") }
          if !reasons.isEmpty {
            warnings.append("\(name)：" + reasons.sorted().joined(separator: "；"))
          }
          continue
        }
        files = listed
      }
      for file in files where file.pathExtension == "yaml" {
        guard
          let attributes = try? file.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey,
          ]),
          attributes.isRegularFile == true, attributes.isSymbolicLink != true,
          let contents = try? String(contentsOf: file, encoding: .utf8),
          !hasConflictMarkers(contents),
          let fields = fields(contents),
          scalar(fields["schema_version"]) == "1",
          let id = scalar(fields["id"]), id == file.deletingPathExtension().lastPathComponent,
          let status = scalar(fields["status"])
        else {
          reasons.insert("存在冲突、损坏或不支持的任务记录")
          continue
        }
        if status == "archived" || (query == nil && ["done", "canceled"].contains(status)) {
          continue
        }
        guard ["backlog", "todo", "in_progress", "in_review", "done", "canceled"].contains(status),
          let title = scalar(fields["title"]), !title.isEmpty,
          let timestamp = scalar(fields["updated_at"]),
          let updated = fractionalDates.date(from: timestamp) ?? dates.date(from: timestamp)
        else {
          reasons.insert("存在冲突、损坏或不支持的任务记录")
          continue
        }
        let workspaceKey = scalar(fields["workspace_key"])
        if let workspace = project.workspaceKey, workspaceKey != workspace {
          if workspaceKey == nil { reasons.insert("无法确认任务工作区") }
          continue
        }
        let ownership = ownership(fields)
        guard let owner = ownership.email else {
          if ownership == .unresolved { reasons.insert("存在无法解析的负责人") }
          continue
        }
        guard !email.isEmpty, matchesEmail(owner, email) else { continue }
        let workBlock = fields["work_block"].flatMap(children)
        // 与 Bosun 原生收件箱一致：交接/验收回执不替代任务的显式 work_block。
        let blockReason = scalar(workBlock?["reason"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let blocked = blockReason.map { !$0.isEmpty } == true
        guard query != nil || blocked || status == "in_review" else { continue }
        let item = WorkItem(
          source: .bosun, id: "bosun:\(checkout):\(id)", project: name,
          title: title,
          status: blocked
            ? .blocked
            : (status == "in_review"
              ? .review
              : (["done", "canceled"].contains(status) ? .ended : .unknown)), updated: updated,
          url: taskURL(workspaceKey: workspaceKey, id: id),
          assigneeLegacyFallback: ownership.isLegacy,
          workspaceKey: workspaceKey,
          requestID: blocked
            ? scalar(workBlock?["since"]).map { "block:\($0)" }
            : (status == "in_review"
              ? reviewRequestID(file: file, id: id, version: scalar(fields["version"]).flatMap(Int.init))
              : nil), workspaces: [repository.path],
          statusReason: blocked ? blockReason : nil)
        if query?.matches(item) != false { items.append(item) }
      }
      if !reasons.isEmpty {
        warnings.append("\(name)：" + reasons.sorted().joined(separator: "；"))
      }
    }
    return WorkSourceSnapshot(
      items: items.sorted { $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated },
      warnings: warnings)
  }

  static func taskURL(workspaceKey: String?, id: String) -> URL? {
    guard let workspaceKey, isValidProjectKey(workspaceKey), isValidTaskID(id) else {
      return nil
    }
    return URL(
      string:
        "bosun://task?project=\(encodeQueryValue(workspaceKey))&id=\(encodeQueryValue(id))")
  }

  private static func isValidProjectKey(_ project: String) -> Bool {
    guard !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !project.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
      !project.contains("://"), !project.contains("@"), !project.contains("\\"),
      !project.hasPrefix("/"), !project.hasPrefix("~/"),
      !project.hasPrefix("./"), !project.hasPrefix("../"),
      !["~", ".", ".."].contains(project),
      !project.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    else {
      return false
    }
    let bytes = Array(project.utf8)
    let isWindowsDrive =
      bytes.count >= 2 && isASCIIAlphabet(bytes[0]) && bytes[1] == 0x3A
      && (bytes.count == 2 || bytes[2] == 0x2F || bytes[2] == 0x5C)
    return !isWindowsDrive
  }

  private static func isValidTaskID(_ id: String) -> Bool {
    guard id.hasPrefix("T-") else { return false }
    let parts = id.dropFirst(2).split(separator: "-", omittingEmptySubsequences: false)
    if parts.count == 3 {
      return parts[0].count == 6 && parts[0].utf8.allSatisfy(isASCIIDigit)
        && parts[1].count == 3 && parts[1].utf8.allSatisfy(isLowercaseCrockfordBase32)
        && parts[2].count == 4 && parts[2].utf8.allSatisfy(isLowercaseCrockfordBase32)
    }
    if parts.count == 2 {
      return parts[0].count == 8 && parts[0].utf8.allSatisfy(isASCIIDigit)
        && (1...10).contains(parts[1].count) && parts[1].utf8.allSatisfy(isASCIIDigit)
    }
    return false
  }

  private static func encodeQueryValue(_ value: String) -> String {
    value.utf8.map { byte in
      isRFC3986Unreserved(byte)
        ? String(UnicodeScalar(byte))
        : String(format: "%%%02X", byte)
    }.joined()
  }

  private static func isASCIIAlphabet(_ byte: UInt8) -> Bool {
    (65...90).contains(byte) || (97...122).contains(byte)
  }

  private static func isASCIIDigit(_ byte: UInt8) -> Bool {
    (48...57).contains(byte)
  }

  private static func isLowercaseCrockfordBase32(_ byte: UInt8) -> Bool {
    isASCIIDigit(byte)
      || (97...104).contains(byte)
      || byte == 106 || byte == 107
      || byte == 109 || byte == 110
      || (112...116).contains(byte)
      || (118...122).contains(byte)
  }

  private static func isRFC3986Unreserved(_ byte: UInt8) -> Bool {
    isASCIIAlphabet(byte) || isASCIIDigit(byte)
      || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
  }

  private static func reviewRequestID(file: URL, id: String, version: Int?) -> String? {
    guard let version else { return nil }
    let events = file.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("events").appendingPathComponent(id)
    guard
      let files = try? FileManager.default.contentsOfDirectory(
        at: events, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    else { return nil }
    var latest: ReviewEvent?
    for file in files where file.pathExtension == "json" {
      guard
        let attributes = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
        attributes.isRegularFile == true, attributes.isSymbolicLink != true,
        let data = try? Data(contentsOf: file),
        let event = try? JSONDecoder().decode(ReviewEvent.self, from: data),
        event.schema_version == 1, event.task_id == id, event.after_version <= version,
        event.changes.status?.after == "in_review", event.changes.status?.before != "in_review",
        latest.map({ event.after_version > $0.after_version }) ?? true
      else { continue }
      latest = event
    }
    return latest.map { "review:\($0.transaction_id)" }
  }

  private struct ReviewEvent: Decodable {
    struct Change: Decodable {
      struct Status: Decodable {
        let before: String?
        let after: String?
      }
      let status: Status?
    }
    let schema_version: Int
    let task_id: String
    let after_version: Int
    let transaction_id: String
    let changes: Change
  }

  // Bosun Task::resolved_assignee / Assignee::from_actor 的 schema 1 只读投影。
  // 显式未分配不回退；只有缺失或 null 的旧负责人允许 human/agent 兼容归属。
  enum Ownership: Equatable {
    case explicit(String)
    case legacy(String)
    case unassigned
    case unresolved

    var email: String? {
      switch self {
      case .explicit(let email), .legacy(let email): email
      case .unassigned, .unresolved: nil
      }
    }

    var isLegacy: Bool {
      if case .legacy = self { return true }
      return false
    }
  }

  static func ownership(_ fields: [String: [String]]) -> Ownership {
    if let assignee = fields["assignee"], !isNull(assignee) {
      if assignee == ["{}"] { return .unassigned }
      guard let values = children(assignee) else { return .unresolved }
      guard let raw = values["email"] else { return .unassigned }
      guard let email = scalar(raw) else { return .unresolved }
      return email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? .unassigned : .explicit(email)
    }
    guard let actor = fields["last_actor"].flatMap(children),
      let kind = scalar(actor["type"])
    else { return .unresolved }
    if kind == "system" { return .unassigned }
    guard ["human", "agent"].contains(kind) else { return .unresolved }
    guard let raw = actor["email"], !isNull(raw) else { return .unassigned }
    guard let email = scalar(raw) else { return .unresolved }
    return email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? .unassigned : .legacy(email)
  }

  private static func isNull(_ lines: [String]) -> Bool {
    lines == ["null"] || lines == ["~"] || lines == [""]
  }

  private static func matchesEmail(_ left: String, _ right: String) -> Bool {
    func normalized(_ value: String) -> [UInt8] {
      value.trimmingCharacters(in: .whitespacesAndNewlines).utf8.map {
        (65...90).contains($0) ? $0 + 32 : $0
      }
    }
    return normalized(left) == normalized(right)
  }

  private static func hasConflictMarkers(_ contents: String) -> Bool {
    // 读取快照时顺带检查本地冲突标记；不启动 Git，也不声称已核实远端同步状态。
    contents.components(separatedBy: .newlines).contains {
      $0.hasPrefix("<<<<<<< ") || $0 == "=======" || $0.hasPrefix(">>>>>>> ")
    }
  }

  static func checkoutName(_ repository: URL) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in repository.path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
    let raw = repository.lastPathComponent.unicodeScalars.map { character -> String in
      let allowed =
        character.isASCII
        && (CharacterSet.alphanumerics.contains(character)
          || "-_.".unicodeScalars.contains(character))
      return allowed ? String(character) : "-"
    }.joined().trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    let slug = raw.isEmpty ? "project" : String(raw.prefix(48))
    return "\(slug)-\(String(format: "%016llx", hash))"
  }

  static func fields(_ text: String) -> [String: [String]]? {
    var result: [String: [String]] = [:]
    var current: String?
    for line in text.components(separatedBy: .newlines) {
      if line.isEmpty || line.hasPrefix("#") || line == "---" { continue }
      if let first = line.first, first.isASCII, first.isLetter,
        let colon = line.firstIndex(of: ":")
      {
        let key = String(line[..<colon])
        guard key.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "_") }),
          result[key] == nil
        else { return nil }
        result[key] = [
          String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        ]
        current = key
      } else if let current {
        result[current, default: []].append(line)
      } else {
        return nil
      }
    }
    return result
  }

  static func children(_ lines: [String]) -> [String: [String]]? {
    guard lines.first == "" else { return nil }
    return fields(
      lines.dropFirst().map { line in
        line.hasPrefix("  ") ? String(line.dropFirst(2)) : line
      }.joined(separator: "\n"))
  }

  static func scalar(_ lines: [String]?) -> String? {
    guard let lines, lines.count == 1, let value = lines.first, !value.isEmpty else { return nil }
    if value.hasPrefix("\"") {
      return try? JSONDecoder().decode(String.self, from: Data(value.utf8))
    }
    if value.hasPrefix("'") {
      guard value.hasSuffix("'"), value.count >= 2 else { return nil }
      let inner = String(value.dropFirst().dropLast())
      guard !inner.replacingOccurrences(of: "''", with: "").contains("'") else { return nil }
      return inner.replacingOccurrences(of: "''", with: "'")
    }
    guard !"|>!&*[{#%@`".contains(value.first!),
      !["null", "~"].contains(value), !value.contains(" #"), !value.contains(": ")
    else { return nil }
    return value
  }

  private struct State: Decodable {
    let schemaVersion: Int
    let projects: [Project]

    enum CodingKeys: String, CodingKey {
      case schemaVersion = "schema_version"
      case projects
    }
  }

  private struct Project: Decodable {
    let name: String
    let path: String
    let repoRoot: String?
    let workspaceKey: String?
    let gitUser: GitUser?

    enum CodingKeys: String, CodingKey {
      case name, path
      case repoRoot = "repo_root"
      case workspaceKey = "workspace_key"
      case gitUser = "git_user"
    }
  }

  private struct GitUser: Decodable {
    let email: String?
  }
}
