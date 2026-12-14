import Foundation

enum AntigravityWorkSource {
  static func load(home: URL, includeReplies: Bool) throws -> [WorkItem] {
    let url = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    let database = try WorkDatabase(url: url)
    let hasParents = try !database.rows(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'conversation_parents'"
    ).isEmpty
    let parentFilter =
      hasParents
      ? "AND NOT EXISTS (SELECT 1 FROM conversation_parents p WHERE p.conversation_id = s.conversation_id AND COALESCE(p.parent_id, '') != '')"
      : ""
    let rows = try database.rows(
      """
      SELECT conversation_id, title, workspace_uris, last_modified_time
      FROM conversation_summaries s
      WHERE COALESCE(parent_conversation_id, '') = '' AND nesting_depth = 0
        AND TRIM(COALESCE(conversation_id, '')) != ''
        AND julianday(last_modified_time) IS NOT NULL
        \(parentFilter)
      ORDER BY julianday(last_modified_time) DESC, conversation_id ASC
      LIMIT 30
      """)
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
        status: .unknown, updated: updated, reply: nil, url: nil)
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
