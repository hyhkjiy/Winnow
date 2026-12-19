import Foundation

enum GeminiWorkSource {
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
    let statusRule: StatusRule

    func makeWorkItem(now: Date) -> WorkItem {
      let status: WorkStatus =
        switch statusRule {
        case .fixed(let fixed): fixed
        case .runningIfRecent(let reference):
          now.timeIntervalSince(reference) < 600 ? .running : .unknown
        }
      return WorkItem(
        source: .geminiCLI,
        id: id,
        project: project,
        title: title,
        status: status,
        updated: updated,
        reply: nil,
        url: nil,
        workspaces: workspaces,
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
    let tmpDir = home.appendingPathComponent(".gemini/tmp", isDirectory: true)
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: tmpDir.path, isDirectory: &isDir), isDir.boolValue else {
      return []
    }

    guard
      let projectDirs = try? fm.contentsOfDirectory(
        at: tmpDir,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles])
    else { return [] }

    var candidates: [(url: URL, modified: Date)] = []
    for dir in projectDirs {
      let chatsDir = dir.appendingPathComponent("chats", isDirectory: true)
      var chatsIsDir: ObjCBool = false
      guard fm.fileExists(atPath: chatsDir.path, isDirectory: &chatsIsDir), chatsIsDir.boolValue,
        let entries = try? fm.contentsOfDirectory(
          at: chatsDir,
          includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
          options: [.skipsHiddenFiles])
      else { continue }
      for entry in entries {
        let name = entry.lastPathComponent
        let ext = entry.pathExtension
        guard name.hasPrefix("session-"), ext == "json" || ext == "jsonl" else { continue }
        let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
        guard values?.isRegularFile == true else { continue }
        candidates.append((entry, values?.contentModificationDate ?? .distantPast))
      }
    }

    candidates.sort {
      if $0.modified != $1.modified { return $0.modified > $1.modified }
      return $0.url.path < $1.url.path
    }

    let maxInspected = query == nil ? 100 : 300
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
    guard let fileURL = findSessionFile(id: item.id, home: home) else {
      return WorkDetailSnapshot(
        excerpt: nil, excerptLabel: "最近回复", errorMessage: errorMessage,
        note: errorMessage == nil ? "暂无可读的最近输出。" : nil)
    }

    let excerpt = extractLastModelExcerpt(at: fileURL)
    return WorkDetailSnapshot(
      excerpt: excerpt, excerptLabel: "最近回复", errorMessage: errorMessage,
      note: excerpt == nil && errorMessage == nil ? "暂无可读的最近输出。" : nil)
  }

  private static func parseSession(at url: URL, mtime: Date, now: Date) -> WorkItem? {
    let parsed = parseCache.value(for: url) {
      if url.pathExtension == "jsonl" {
        return parseJSONLSessionRecord(at: url, mtime: mtime)
      }
      return parseJSONSnapshotSessionRecord(at: url, mtime: mtime)
    }
    return parsed?.makeWorkItem(now: now)
  }

  private static func parseJSONSnapshotSessionRecord(at url: URL, mtime: Date) -> ParsedSession? {
    guard let data = try? Data(contentsOf: url),
      !data.isEmpty,
      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }

    let sessionID =
      nonEmpty(obj["sessionId"] as? String)
      ?? nonEmpty(obj["session_id"] as? String)
      ?? fallbackSessionID(from: url)
    guard !sessionID.isEmpty else { return nil }

    let cwd = nonEmpty(obj["cwd"] as? String) ?? nonEmpty(obj["projectRoot"] as? String)
    let updated =
      parseTimestamp(obj["lastUpdated"])
      ?? parseTimestamp(obj["updatedAt"])
      ?? parseTimestamp(obj["startTime"])
      ?? mtime

    let messages = obj["messages"] as? [[String: Any]] ?? []
    var firstPrompt: String?
    for message in messages {
      if isUserRole(message), let text = extractMessageText(message) {
        firstPrompt = WorkHookIngest.sanitizeReason(text, maxLength: 120)
        break
      }
    }

    let statusRule: ParsedSession.StatusRule
    if let last = messages.last {
      let lastUpdated = parseTimestamp(last["timestamp"]) ?? updated
      if isModelRole(last) {
        statusRule = .fixed(.ended)
      } else if isUserRole(last) {
        statusRule = .runningIfRecent(since: lastUpdated)
      } else {
        statusRule = .fixed(.unknown)
      }
    } else {
      statusRule = .fixed(.unknown)
    }

    let title = firstPrompt ?? "Gemini CLI · \(sessionID.suffix(8))"
    let (project, workspaces) = resolveProject(cwd: cwd)

    return ParsedSession(
      id: sessionID,
      project: project,
      title: title,
      updated: updated,
      workspaces: workspaces,
      statusRule: statusRule)
  }

  private static func parseJSONLSessionRecord(at url: URL, mtime: Date) -> ParsedSession? {
    guard let (headLines, tailLines) = readHeadAndTailLines(of: url) else { return nil }
    let headObjects = headLines.compactMap(parseJSONObject)
    let tailObjects = tailLines.compactMap(parseJSONObject)
    guard !headObjects.isEmpty || !tailObjects.isEmpty else { return nil }

    var sessionID: String?
    var cwd: String?
    var firstPrompt: String?

    for obj in headObjects {
      if sessionID == nil {
        sessionID = nonEmpty(obj["sessionId"] as? String) ?? nonEmpty(obj["session_id"] as? String)
      }
      if cwd == nil {
        cwd = nonEmpty(obj["cwd"] as? String) ?? nonEmpty(obj["projectRoot"] as? String)
      }
      if firstPrompt == nil, isUserRole(obj), let text = extractMessageText(obj) {
        firstPrompt = WorkHookIngest.sanitizeReason(text, maxLength: 120)
      }
    }

    var updated = mtime
    var statusRule: ParsedSession.StatusRule = .fixed(.unknown)
    var resolvedStatus = false

    for obj in tailObjects.reversed() {
      if sessionID == nil {
        sessionID = nonEmpty(obj["sessionId"] as? String) ?? nonEmpty(obj["session_id"] as? String)
      }
      if cwd == nil {
        cwd = nonEmpty(obj["cwd"] as? String) ?? nonEmpty(obj["projectRoot"] as? String)
      }
      if updated == mtime, let ts = parseTimestamp(obj["timestamp"] ?? obj["lastUpdated"]) {
        updated = ts
      }
      if !resolvedStatus {
        if isModelRole(obj) {
          statusRule = .fixed(.ended)
          resolvedStatus = true
        } else if isUserRole(obj) {
          statusRule = .runningIfRecent(since: updated)
          resolvedStatus = true
        }
      }
    }

    let resolvedID = sessionID ?? fallbackSessionID(from: url)
    guard !resolvedID.isEmpty else { return nil }
    let title = firstPrompt ?? "Gemini CLI · \(resolvedID.suffix(8))"
    let (project, workspaces) = resolveProject(cwd: cwd)

    return ParsedSession(
      id: resolvedID,
      project: project,
      title: title,
      updated: updated,
      workspaces: workspaces,
      statusRule: statusRule)
  }

  private static func extractLastModelExcerpt(at url: URL) -> String? {
    if url.pathExtension == "jsonl" {
      guard let lines = readTailLines(of: url, limit: detailTailBytes) else { return nil }
      for line in lines.reversed() {
        guard let obj = parseJSONObject(line), isModelRole(obj),
          let text = extractMessageText(obj)
        else { continue }
        return String(text.suffix(1500))
      }
      return nil
    }
    guard let data = try? Data(contentsOf: url),
      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let messages = obj["messages"] as? [[String: Any]]
    else { return nil }
    for message in messages.reversed() {
      if isModelRole(message), let text = extractMessageText(message) {
        return String(text.suffix(1500))
      }
    }
    return nil
  }

  private static func findSessionFile(id: String, home: URL) -> URL? {
    guard !id.isEmpty, !id.contains("/"), !id.contains("\\"), id != ".", id != ".." else {
      return nil
    }
    let tmpDir = home.appendingPathComponent(".gemini/tmp", isDirectory: true)
    let fm = FileManager.default
    guard
      let dirs = try? fm.contentsOfDirectory(
        at: tmpDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    else { return nil }

    for dir in dirs {
      let chatsDir = dir.appendingPathComponent("chats", isDirectory: true)
      guard
        let entries = try? fm.contentsOfDirectory(
          at: chatsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
      else { continue }
      for entry in entries where entry.lastPathComponent.hasPrefix("session-") {
        if entry.deletingPathExtension().lastPathComponent.contains(id) {
          return entry
        }
        if entry.pathExtension == "json",
          let data = try? Data(contentsOf: entry),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          (obj["sessionId"] as? String == id || obj["session_id"] as? String == id)
        {
          return entry
        }
        if entry.pathExtension == "jsonl",
          let (headLines, _) = readHeadAndTailLines(of: entry),
          let first = headLines.lazy.compactMap(parseJSONObject).first(where: {
            $0["sessionId"] != nil || $0["session_id"] != nil
          }),
          (first["sessionId"] as? String == id || first["session_id"] as? String == id)
        {
          return entry
        }
      }
    }
    return nil
  }

  private static func fallbackSessionID(from url: URL) -> String {
    let stem = url.deletingPathExtension().lastPathComponent
    if stem.hasPrefix("session-") {
      return String(stem.dropFirst("session-".count))
    }
    return stem
  }

  private static func isUserRole(_ obj: [String: Any]) -> Bool {
    let role = (obj["role"] as? String ?? obj["type"] as? String ?? "").lowercased()
    return role == "user"
  }

  private static func isModelRole(_ obj: [String: Any]) -> Bool {
    let role = (obj["role"] as? String ?? obj["type"] as? String ?? "").lowercased()
    return role == "gemini" || role == "model" || role == "assistant"
  }

  private static func extractMessageText(_ obj: [String: Any]) -> String? {
    if let text = nonEmpty(obj["content"] as? String) { return text }
    if let text = nonEmpty(obj["text"] as? String) { return text }
    if let parts = obj["parts"] as? [[String: Any]] {
      for part in parts {
        if let text = nonEmpty(part["text"] as? String) { return text }
      }
    }
    if let content = obj["content"] as? [[String: Any]] {
      for part in content {
        if let text = nonEmpty(part["text"] as? String) { return text }
      }
    }
    return nil
  }

  private static func resolveProject(cwd: String?) -> (project: String, workspaces: [String]) {
    guard let cwd = nonEmpty(cwd) else { return ("Gemini CLI", []) }
    if let root = WorkAssociationWorkspace.repositoryRoot(for: cwd) {
      let name = root.lastPathComponent
      let workspaces = root.path != cwd ? [cwd, root.path] : [cwd]
      return (name.isEmpty ? "Gemini CLI" : name, workspaces)
    }
    let name = URL(fileURLWithPath: cwd).lastPathComponent
    return (name.isEmpty || name == "/" ? "Gemini CLI" : name, [cwd])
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
