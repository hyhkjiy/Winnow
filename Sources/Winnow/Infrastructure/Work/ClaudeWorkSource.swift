import Foundation

enum ClaudeWorkSource {
  private struct ParsedSession {
    enum StatusRule {
      case fixed(WorkStatus)
      case runningIfRecent(since: Date)
    }

    let id: String
    let project: String
    let title: String
    let updated: Date
    let workspaces: [String]
    let gitBranch: String?
    let statusRule: StatusRule

    func makeWorkItem(now: Date) -> WorkItem {
      let status: WorkStatus =
        switch statusRule {
        case .fixed(let fixed): fixed
        case .runningIfRecent(let reference):
          now.timeIntervalSince(reference) < 600 ? .running : .unknown
        }
      return WorkItem(
        source: .claudeCode,
        id: id,
        project: project,
        title: title,
        status: status,
        updated: updated,
        reply: nil,
        url: nil,
        workspaces: workspaces,
        gitBranch: gitBranch,
        isCLI: true
      )
    }
  }

  private static let headChunkBytes = 32_768
  private static let tailChunkBytes = 32_768
  private static let detailTailBytes = 65_536
  private static let parseCache = WorkSessionParseCache<ParsedSession>()

  static func load(
    home: URL,
    now: Date = Date(),
    history query: WorkHistoryQuery? = nil
  ) throws -> [WorkItem] {
    let projectsDir = home.appendingPathComponent(".claude/projects", isDirectory: true)
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: projectsDir.path, isDirectory: &isDir), isDir.boolValue else {
      return []
    }

    guard
      let projectDirs = try? fm.contentsOfDirectory(
        at: projectsDir,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles])
    else { return [] }

    var candidates: [(url: URL, modified: Date)] = []
    for dir in projectDirs {
      guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
        let entries = try? fm.contentsOfDirectory(
          at: dir,
          includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
          options: [.skipsHiddenFiles])
      else { continue }
      for entry in entries where entry.pathExtension == "jsonl" {
        let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
        guard values?.isRegularFile == true else { continue }
        candidates.append((entry, values?.contentModificationDate ?? .distantPast))
      }
    }

    candidates.sort {
      if $0.modified != $1.modified { return $0.modified > $1.modified }
      return $0.url.path < $1.url.path
    }

    let maxInspected = query == nil ? 120 : 400
    let maxResults = query == nil ? 30 : 201
    var items: [WorkItem] = []

    for candidate in candidates.prefix(maxInspected) {
      if Task.isCancelled { break }
      guard let item = parseSession(at: candidate.url, mtime: candidate.modified, now: now) else {
        continue
      }
      if let query, !query.matches(item) { continue }
      items.append(item)
      if items.count >= maxResults { break }
    }
    return items
  }

  static func loadDetail(
    for item: WorkItem,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> WorkDetailSnapshot {
    let errorMessage = nonEmpty(item.statusReason)
    guard let fileURL = findSessionFile(id: item.id, workspaces: item.workspaces, home: home),
      let tail = readTailLines(of: fileURL, limit: detailTailBytes)
    else {
      return WorkDetailSnapshot(
        excerpt: nil, excerptLabel: "最近回复", errorMessage: errorMessage,
        note: errorMessage == nil ? "暂无可读的最近输出。" : nil)
    }

    var excerpt: String?
    for line in tail.reversed() {
      guard let obj = parseJSONObject(line) else { continue }
      if obj["type"] as? String == "assistant",
        let message = obj["message"] as? [String: Any],
        let text = extractText(from: message["content"])
      {
        excerpt = String(text.suffix(1500))
        break
      }
    }

    return WorkDetailSnapshot(
      excerpt: excerpt, excerptLabel: "最近回复", errorMessage: errorMessage,
      note: excerpt == nil && errorMessage == nil ? "暂无可读的最近输出。" : nil)
  }

  private static func parseSession(at url: URL, mtime: Date, now: Date) -> WorkItem? {
    let parsed = parseCache.value(for: url) {
      parseSessionRecord(at: url, mtime: mtime)
    }
    return parsed?.makeWorkItem(now: now)
  }

  private static func parseSessionRecord(at url: URL, mtime: Date) -> ParsedSession? {
    guard let (headLines, tailLines) = readHeadAndTailLines(of: url) else { return nil }
    guard !headLines.isEmpty || !tailLines.isEmpty else { return nil }

    let headObjects = headLines.compactMap(parseJSONObject)
    let tailObjects = tailLines.compactMap(parseJSONObject)
    guard !headObjects.isEmpty || !tailObjects.isEmpty else { return nil }

    if headObjects.contains(where: isSDKAutomated) || tailObjects.contains(where: isSDKAutomated) {
      return nil
    }

    if let firstConversational = headObjects.first(where: {
      let type = $0["type"] as? String
      return type == "user" || type == "assistant"
    }), firstConversational["isSidechain"] as? Bool == true {
      return nil
    }

    var sessionID: String?
    var cwd: String?
    var gitBranch: String?
    var firstPrompt: String?

    for obj in headObjects {
      if sessionID == nil {
        sessionID = nonEmpty(obj["sessionId"] as? String) ?? nonEmpty(obj["session_id"] as? String)
      }
      if cwd == nil { cwd = nonEmpty(obj["cwd"] as? String) }
      if gitBranch == nil {
        let branch = nonEmpty(obj["gitBranch"] as? String)
        if branch != "HEAD" { gitBranch = branch }
      }
      if firstPrompt == nil, obj["type"] as? String == "user", obj["isMeta"] as? Bool != true,
        let message = obj["message"] as? [String: Any],
        let text = extractText(from: message["content"])
      {
        firstPrompt = WorkHookIngest.sanitizeReason(text, maxLength: 120)
      }
    }

    var lastPrompt: String?
    var updated = mtime
    var statusRule: ParsedSession.StatusRule = .fixed(.unknown)
    var resolvedStatus = false

    for obj in tailObjects.reversed() {
      if sessionID == nil {
        sessionID = nonEmpty(obj["sessionId"] as? String) ?? nonEmpty(obj["session_id"] as? String)
      }
      if cwd == nil { cwd = nonEmpty(obj["cwd"] as? String) }
      if gitBranch == nil {
        let branch = nonEmpty(obj["gitBranch"] as? String)
        if branch != "HEAD" { gitBranch = branch }
      }
      if lastPrompt == nil, obj["type"] as? String == "last-prompt",
        let text = nonEmpty(obj["lastPrompt"] as? String)
      {
        lastPrompt = WorkHookIngest.sanitizeReason(text, maxLength: 120)
      }
      if updated == mtime, let ts = parseTimestamp(obj["timestamp"]) {
        updated = ts
      }
      if !resolvedStatus {
        let type = obj["type"] as? String ?? ""
        let subtype = obj["subtype"] as? String ?? ""
        switch type {
        case "last-prompt":
          statusRule = .fixed(.ended)
          resolvedStatus = true
        case "system" where subtype == "stop_hook_summary" || subtype == "turn_duration":
          statusRule = .fixed(.ended)
          resolvedStatus = true
        case "assistant":
          if let message = obj["message"] as? [String: Any],
            nonEmpty(message["stop_reason"] as? String) != nil
          {
            statusRule = .fixed(.ended)
          } else {
            statusRule = .runningIfRecent(since: updated)
          }
          resolvedStatus = true
        case "user", "progress":
          statusRule = .runningIfRecent(since: updated)
          resolvedStatus = true
        default:
          break
        }
      }
    }

    let resolvedID = sessionID ?? url.deletingPathExtension().lastPathComponent
    guard !resolvedID.isEmpty else { return nil }
    let title = firstPrompt ?? lastPrompt ?? "Claude Code · \(resolvedID.suffix(8))"
    let (project, workspaces) = resolveProject(cwd: cwd)

    return ParsedSession(
      id: resolvedID,
      project: project,
      title: title,
      updated: updated,
      workspaces: workspaces,
      gitBranch: gitBranch,
      statusRule: statusRule)
  }

  private static func isSDKAutomated(_ obj: [String: Any]) -> Bool {
    if obj["entrypoint"] as? String == "sdk-cli" { return true }
    if obj["turnOrigin"] as? String == "sdk" { return true }
    if obj["promptSource"] as? String == "sdk" { return true }
    return false
  }

  private static func resolveProject(cwd: String?) -> (project: String, workspaces: [String]) {
    guard let cwd = nonEmpty(cwd) else { return ("Claude Code", []) }
    if let root = WorkAssociationWorkspace.repositoryRoot(for: cwd) {
      let name = root.lastPathComponent
      let workspaces = root.path != cwd ? [cwd, root.path] : [cwd]
      return (name.isEmpty ? "Claude Code" : name, workspaces)
    }
    let name = URL(fileURLWithPath: cwd).lastPathComponent
    return (name.isEmpty || name == "/" ? "Claude Code" : name, [cwd])
  }

  private static func findSessionFile(id: String, workspaces: [String], home: URL) -> URL? {
    guard !id.isEmpty, !id.contains("/"), !id.contains("\\"), id != ".", id != ".." else {
      return nil
    }
    let projectsDir = home.appendingPathComponent(".claude/projects", isDirectory: true)
    let fm = FileManager.default
    let fileName = "\(id).jsonl"

    for ws in workspaces {
      let encoded = ws.replacingOccurrences(of: "/", with: "-")
      let candidate = projectsDir.appendingPathComponent(encoded, isDirectory: true)
        .appendingPathComponent(fileName)
      if fm.fileExists(atPath: candidate.path) { return candidate }
    }

    guard
      let dirs = try? fm.contentsOfDirectory(
        at: projectsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    else { return nil }
    for dir in dirs {
      let candidate = dir.appendingPathComponent(fileName)
      if fm.fileExists(atPath: candidate.path) { return candidate }
    }
    return nil
  }

  private static func readHeadAndTailLines(of url: URL) -> ([String], [String])? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let end = try? handle.seekToEnd(), end > 0 else { return nil }

    if end <= UInt64(headChunkBytes + tailChunkBytes) {
      guard (try? handle.seek(toOffset: 0)) != nil,
        let data = try? handle.readToEnd()
      else { return nil }
      let lines = splitNonEmptyLines(data, dropFirst: false, dropLast: false)
      return (lines, lines)
    }

    guard (try? handle.seek(toOffset: 0)) != nil,
      let headData = try? handle.read(upToCount: headChunkBytes)
    else { return nil }
    let headLines = splitNonEmptyLines(headData, dropFirst: false, dropLast: true)

    let tailOffset = end - UInt64(tailChunkBytes)
    guard (try? handle.seek(toOffset: tailOffset)) != nil,
      let tailData = try? handle.readToEnd()
    else { return (headLines, []) }
    let tailLines = splitNonEmptyLines(tailData, dropFirst: true, dropLast: false)
    return (headLines, tailLines)
  }

  private static func readTailLines(of url: URL, limit: Int) -> [String]? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let end = try? handle.seekToEnd(), end > 0 else { return nil }
    let offset = end > UInt64(limit) ? end - UInt64(limit) : 0
    guard (try? handle.seek(toOffset: offset)) != nil,
      let data = try? handle.readToEnd()
    else { return nil }
    return splitNonEmptyLines(data, dropFirst: offset > 0, dropLast: false)
  }

  private static func splitNonEmptyLines(_ data: Data, dropFirst: Bool, dropLast: Bool) -> [String] {
    var text = String(decoding: data, as: UTF8.self)
    if dropFirst, let firstNewline = text.firstIndex(of: "\n") {
      text = String(text[text.index(after: firstNewline)...])
    }
    if dropLast, !text.hasSuffix("\n"), let lastNewline = text.lastIndex(of: "\n") {
      text = String(text[..<lastNewline])
    }
    return text.components(separatedBy: .newlines).filter {
      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }

  private static func parseJSONObject(_ line: String) -> [String: Any]? {
    guard let data = line.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  private static func extractText(from content: Any?) -> String? {
    if let text = nonEmpty(content as? String) { return text }
    if let blocks = content as? [[String: Any]] {
      for block in blocks {
        if block["type"] as? String == "text", let text = nonEmpty(block["text"] as? String) {
          return text
        }
      }
    }
    return nil
  }

  private static func parseTimestamp(_ value: Any?) -> Date? {
    if let raw = value as? String {
      return ISO8601Timestamp.date(from: raw)
    }
    if let num = value as? Double, num.isFinite {
      return Date(timeIntervalSince1970: num > 10_000_000_000 ? num / 1000 : num)
    }
    return nil
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    return trimmed
  }
}
