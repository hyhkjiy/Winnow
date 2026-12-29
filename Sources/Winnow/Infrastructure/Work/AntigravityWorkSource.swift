import Foundation

enum AntigravityWorkSource {
  private static let cacheLock = NSLock()
  private static var fallbackCache:
    (
      url: URL, version: WorkDatabase.Version,
      query: WorkHistoryQuery?, items: [WorkItem]
    )?

  static func load(
    home: URL, includeReplies: Bool, history query: WorkHistoryQuery? = nil,
    now: Date = Date(),
    snapshot: (URL) throws -> WorkDatabase = { try WorkDatabase(snapshotOf: $0) }
  ) throws -> [WorkItem] {
    let url = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    guard try WorkDatabase.exists(at: url) else { return [] }
    do {
      return try load(
        database: WorkDatabase(url: url), home: home, history: query, now: now)
    } catch let failure as WorkDatabase.Failure where failure.canRetryWithSnapshot {
      // Only a failed read-only open/WAL access needs a private copy. Normal refreshes
      // query metadata directly; busy, schema and corrupt errors are not copied away.
      let version = try WorkDatabase.version(of: url)
      if let items = cacheLock.withLock({
        fallbackCache.flatMap {
          $0.url == url && $0.version == version && $0.query == query ? $0.items : nil
        }
      }) {
        return items
      }
      let items = try load(
        database: snapshot(url), home: home, history: query, now: now)
      if try WorkDatabase.version(of: url) == version {
        cacheLock.withLock { fallbackCache = (url, version, query, items) }
      }
      return items
    }
  }

  private static func load(
    database: WorkDatabase, home: URL, history query: WorkHistoryQuery?, now: Date
  ) throws -> [WorkItem] {
    let columns = try requireColumns(
      [
        "conversation_id", "title", "workspace_uris", "last_modified_time",
        "parent_conversation_id", "nesting_depth",
      ],
      table: "conversation_summaries", database: database)
    let hasParents = try !database.rows(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'conversation_parents'"
    ).isEmpty
    if hasParents {
      _ = try requireColumns(
        ["conversation_id", "parent_id"], table: "conversation_parents", database: database)
    }
    let parentFilter =
      hasParents
      ? "AND NOT EXISTS (SELECT 1 FROM conversation_parents p WHERE p.conversation_id = s.conversation_id AND COALESCE(p.parent_id, '') != '')"
      : ""
    let statusColumn = columns.contains("status") ? "s.status" : "'' AS status"
    let killedColumn = columns.contains("killed") ? "s.killed" : "0 AS killed"
    let notFullyIdleColumn =
      columns.contains("not_fully_idle") ? "s.not_fully_idle" : "0 AS not_fully_idle"
    let sourceColumn = columns.contains("source") ? "s.source" : "'' AS source"
    let previewColumn = columns.contains("preview") ? "s.preview" : "'' AS preview"
    let select = """
      SELECT conversation_id, title, workspace_uris, last_modified_time, \(statusColumn), \(killedColumn), \(notFullyIdleColumn), \(sourceColumn), \(previewColumn)
      FROM conversation_summaries s
      WHERE COALESCE(parent_conversation_id, '') = '' AND nesting_depth = 0
        AND TRIM(COALESCE(conversation_id, '')) != ''
        AND julianday(last_modified_time) IS NOT NULL
        AND LOWER(COALESCE(s.workspace_uris, '')) NOT LIKE '%/bosun/chat/harness%'
        AND LOWER(COALESCE(s.workspace_uris, '')) NOT LIKE '%/bosun-agy-%'
        AND LOWER(COALESCE(s.workspace_uris, '')) NOT LIKE '%/bosun-opencode-test-%'
        \(parentFilter)
      """
    let rows =
      try query.map {
        try $0.rows(
          in: database, select: select, id: "s.conversation_id", title: "s.title",
          workspace:
            "(SELECT group_concat(value, ' ') FROM json_each(CASE WHEN json_valid(s.workspace_uris) THEN s.workspace_uris ELSE '[]' END))",
          order: "julianday(last_modified_time) DESC, s.conversation_id ASC")
      }
      ?? database.rows(
        select + " ORDER BY julianday(last_modified_time) DESC, conversation_id ASC LIMIT 30")
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let standard = ISO8601DateFormatter()
    return rows.compactMap { row in
      guard let id = row["conversation_id"], let timestamp = row["last_modified_time"] else {
        return nil
      }
      let normalized = timestamp.replacingOccurrences(of: " ", with: "T")
      guard let updated = fractional.date(from: normalized) ?? standard.date(from: normalized)
      else {
        return nil
      }
      let workspaces =
        row["workspace_uris"]?.data(using: .utf8).flatMap {
          try? JSONDecoder().decode([String].self, from: $0)
        } ?? []
      if !workspaces.isEmpty && workspaces.allSatisfy(WorkProjectResolver.isNoisePath) {
        return nil
      }
      let isCLI =
        row["source"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        == "CORTEX_TRAJECTORY_SOURCE_CLI"
      let title = row["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let resolvedTitle: String
      if !title.isEmpty {
        resolvedTitle = title
      } else if isCLI, let previewTitle = sanitizePreviewTitle(row["preview"]) {
        resolvedTitle = previewTitle
      } else {
        resolvedTitle = "Antigravity 会话"
      }
      let status = resolveStatus(
        rawStatus: row["status"], killed: row["killed"], notFullyIdle: row["not_fully_idle"],
        updated: updated, home: home, id: id, now: now)
      var item = WorkItem(
        source: .antigravity, id: id,
        project: projectName(row["workspace_uris"]),
        title: resolvedTitle,
        status: status, updated: updated, reply: nil, url: nil,
        workspaces: workspaces,
        isCLI: isCLI)
      item.hasUnreadResult = status == .unread
      return item
    }
  }

  private static func sanitizePreviewTitle(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard !collapsed.isEmpty,
      collapsed.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) })
    else { return nil }
    if collapsed.count > 80 {
      return String(collapsed.prefix(80)) + "…"
    }
    return collapsed
  }

  private static func resolveStatus(
    rawStatus: String?, killed: String?, notFullyIdle: String?, updated: Date, home: URL,
    id: String, now: Date
  ) -> WorkStatus {
    if isTruthyFlag(killed) {
      return .ended
    }
    if isTruthyFlag(notFullyIdle) {
      return .running
    }
    switch rawStatus?.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "CASCADE_RUN_STATUS_RUNNING", "CASCADE_RUN_STATUS_BUSY", "CASCADE_RUN_STATUS_CANCELING":
      return .running
    case "CASCADE_RUN_STATUS_IDLE":
      if abs(now.timeIntervalSince(updated)) < 86_400,
        let viewed = lastUserViewTime(home: home, conversationID: id),
        updated > viewed
      {
        return .unread
      }
      return .ended
    default:
      return .unknown
    }
  }

  private static func isTruthyFlag(_ raw: String?) -> Bool {
    let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return value == "1" || value == "true"
  }

  private static func lastUserViewTime(home: URL, conversationID: String) -> Date? {
    guard !conversationID.isEmpty, !conversationID.contains("/"), !conversationID.contains("\\"),
      conversationID != ".", conversationID != ".."
    else { return nil }
    let file =
      home
      .appendingPathComponent(".gemini/antigravity/annotations", isDirectory: true)
      .appendingPathComponent("\(conversationID).pbtxt")
    guard let content = try? String(contentsOf: file, encoding: .utf8),
      let blockRange = content.range(
        of: #"last_user_view_time:\s*\{[^}]*\}"#, options: .regularExpression)
    else { return nil }
    let block = String(content[blockRange])
    guard let seconds = integerField("seconds", in: block) else { return nil }
    let nanos = integerField("nanos", in: block) ?? 0
    return Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanos) / 1_000_000_000)
  }

  private static func integerField(_ name: String, in text: String) -> Int64? {
    guard
      let matchRange = text.range(
        of: #"\b\#(name):\s*(\d+)"#, options: .regularExpression),
      let colon = text[matchRange].firstIndex(of: ":")
    else { return nil }
    let digits = text[text.index(after: colon)..<matchRange.upperBound]
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return Int64(digits)
  }

  @discardableResult
  private static func requireColumns(
    _ required: Set<String>, table: String, database: WorkDatabase
  ) throws -> Set<String> {
    let columns = Set(try database.rows("PRAGMA table_info(\(table))").compactMap { $0["name"] })
    guard required.isSubset(of: columns) else {
      throw WorkDatabase.Failure(kind: .unsupportedSchema, operation: .prepare)
    }
    return columns
  }

  private static func projectName(_ value: String?) -> String {
    guard let data = value?.data(using: .utf8),
      let uris = try? JSONDecoder().decode([String].self, from: data)
    else { return "Antigravity" }
    for uri in uris {
      if let url = URL(string: uri), url.isFileURL, !url.lastPathComponent.isEmpty,
        url.path != "/"
      {
        return url.lastPathComponent
      }
    }
    return "Antigravity"
  }
}
