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
    snapshot: (URL) throws -> WorkDatabase = { try WorkDatabase(snapshotOf: $0) }
  ) throws -> [WorkItem] {
    let url = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    guard try WorkDatabase.exists(at: url) else { return [] }
    do {
      return try load(database: WorkDatabase(url: url), history: query)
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
      let items = try load(database: snapshot(url), history: query)
      if try WorkDatabase.version(of: url) == version {
        cacheLock.withLock { fallbackCache = (url, version, query, items) }
      }
      return items
    }
  }

  private static func load(database: WorkDatabase, history query: WorkHistoryQuery?) throws
    -> [WorkItem]
  {
    try requireColumns(
      [
        "conversation_id", "title", "workspace_uris", "last_modified_time",
        "parent_conversation_id", "nesting_depth",
      ],
      table: "conversation_summaries", database: database)
    let hasParents = try !database.rows(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'conversation_parents'"
    ).isEmpty
    if hasParents {
      try requireColumns(
        ["conversation_id", "parent_id"], table: "conversation_parents", database: database)
    }
    let parentFilter =
      hasParents
      ? "AND NOT EXISTS (SELECT 1 FROM conversation_parents p WHERE p.conversation_id = s.conversation_id AND COALESCE(p.parent_id, '') != '')"
      : ""
    let select = """
      SELECT conversation_id, title, workspace_uris, last_modified_time
      FROM conversation_summaries s
      WHERE COALESCE(parent_conversation_id, '') = '' AND nesting_depth = 0
        AND TRIM(COALESCE(conversation_id, '')) != ''
        AND julianday(last_modified_time) IS NOT NULL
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
      let title = row["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return WorkItem(
        source: .antigravity, id: id,
        project: projectName(row["workspace_uris"]),
        title: title.isEmpty ? "Antigravity 会话" : title,
        status: .unknown, updated: updated, reply: nil, url: nil,
        workspaces: row["workspace_uris"]?.data(using: .utf8).flatMap {
          try? JSONDecoder().decode([String].self, from: $0)
        } ?? [])
    }
  }

  private static func requireColumns(
    _ required: Set<String>, table: String, database: WorkDatabase
  ) throws {
    let columns = Set(try database.rows("PRAGMA table_info(\(table))").compactMap { $0["name"] })
    guard required.isSubset(of: columns) else {
      throw WorkDatabase.Failure(kind: .unsupportedSchema, operation: .prepare)
    }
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
