import Foundation

enum OpenCodeWorkSource {
  static func load(home: URL, includeReplies: Bool, history query: WorkHistoryQuery? = nil) throws
    -> [WorkItem]
  {
    let url = home.appendingPathComponent(".local/share/opencode/opencode.db")
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    let database = try WorkDatabase(url: url)
    let tables = Set(
      try database.rows(
        """
        SELECT name FROM sqlite_master WHERE type = 'table'
          AND name IN ('session_v2', 'session_message', 'session_part')
        """
      ).compactMap { $0["name"] })
    guard tables.contains("session_v2") else {
      if query != nil { throw CocoaError(.fileReadCorruptFile) }
      return []
    }
    let select = """
      SELECT id, directory, title, time_updated, idle_outcome, time_idle, time_busy, time_viewed
      FROM session_v2
      WHERE parent_id IS NULL AND time_archived IS NULL
      """
    let sessions =
      try query.map {
        try $0.rows(
          in: database, select: select, id: "id", title: "title", workspace: "directory",
          order: "time_updated DESC, id DESC")
      } ?? database.rows(select + " ORDER BY time_updated DESC, id DESC LIMIT 30")
    let now = Date().timeIntervalSince1970 * 1000
    return try sessions.compactMap { session in
      guard let id = session["id"], let directory = session["directory"],
        let rawUpdated = session["time_updated"],
        let milliseconds = Double(rawUpdated), milliseconds.isFinite
      else { return nil }
      let idle = timestamp(session["time_idle"])
      let busy = timestamp(session["time_busy"]) ?? 0
      let viewed = timestamp(session["time_viewed"])
      let outcome = session["idle_outcome"]
      if query != nil {
        let status = idleStatus(
          outcome: outcome, idle: idle, busy: busy, viewed: viewed, now: now,
          matchesMessage: true)
        var item = WorkItem(
          source: .openCode, id: id,
          project: URL(fileURLWithPath: directory).lastPathComponent,
          title: session["title"] ?? "OpenCode", status: status,
          updated: Date(timeIntervalSince1970: milliseconds / 1000), workspaces: [directory])
        item.hasUnreadResult = status == .unread
        return item
      }
      let message =
        tables.contains("session_message")
        ? try database.rows(
          """
          SELECT id, seq, type,
            CASE WHEN json_valid(data) THEN json_extract(data, '$.time.created') END AS created,
            CASE WHEN json_valid(data) THEN json_extract(data, '$.outcome') END AS outcome,
            CASE WHEN json_valid(data) THEN json_extract(data, '$.time.completed') END AS completed,
            CASE WHEN json_valid(data) THEN json_extract(data, '$.finish') END AS finish,
            CASE WHEN json_valid(data) THEN json_type(data, '$.error') END AS error
          FROM session_message WHERE session_id = ?
          ORDER BY seq DESC LIMIT 1
          """, bindings: [id]
        ).first : nil
      let idleMatchesMessage =
        !tables.contains("session_message")
        || (message?["type"] == "idle" && timestamp(message?["created"]) == idle
          && message?["outcome"] == outcome)
      let currentIdle = idle.map { $0 >= busy && idleMatchesMessage } ?? false
      var status = idleStatus(
        outcome: outcome, idle: idle, busy: busy, viewed: viewed, now: now,
        matchesMessage: idleMatchesMessage)
      if status == .unknown, !currentIdle, isCompletedAssistant(message),
        let completed = timestamp(message?["completed"]), completed >= busy
      {
        status = .ended
      }
      var reply: String?
      var assistant = message
      if includeReplies, currentIdle, outcome == "succeeded", let seq = message?["seq"] {
        assistant = try database.rows(
          """
          SELECT id, type,
            CASE WHEN json_valid(data) THEN json_extract(data, '$.time.completed') END AS completed,
            CASE WHEN json_valid(data) THEN json_extract(data, '$.finish') END AS finish,
            CASE WHEN json_valid(data) THEN json_type(data, '$.error') END AS error
          FROM session_message WHERE session_id = ? AND seq < CAST(? AS INTEGER)
            AND type IN ('assistant', 'user', 'synthetic', 'compaction')
          ORDER BY seq DESC LIMIT 1
          """, bindings: [id, seq]
        ).first
      }
      if includeReplies, status == .ended || status == .unread,
        isCompletedAssistant(assistant), let messageID = assistant?["id"],
        let completed = timestamp(assistant?["completed"]), completed >= busy,
        !currentIdle || (outcome == "succeeded" && completed <= (idle ?? 0))
      {
        var text: String?
        if tables.contains("session_part") {
          text = try database.rows(
            """
            SELECT substr(json_extract(data, '$.text'), -1500) AS tail FROM session_part
            WHERE message_id = ? AND session_id = ? AND json_valid(data)
              AND type = 'text'
              AND json_type(data, '$.text') = 'text'
              AND coalesce(json_extract(data, '$.synthetic'), 0) = 0
              AND coalesce(json_extract(data, '$.ignored'), 0) = 0
            ORDER BY ordinal DESC LIMIT 1
            """, bindings: [messageID, id]
          ).first?["tail"]
        }
        if text == nil {
          text = try database.rows(
            """
            SELECT substr(json_extract(content.value, '$.text'), -1500) AS tail
            FROM session_message AS message,
              json_each(CASE WHEN json_valid(message.data)
                THEN json_extract(message.data, '$.content') END) AS content
            WHERE message.id = ? AND message.session_id = ?
              AND json_extract(content.value, '$.type') = 'text'
              AND json_type(content.value, '$.text') = 'text'
              AND coalesce(json_extract(content.value, '$.synthetic'), 0) = 0
              AND coalesce(json_extract(content.value, '$.ignored'), 0) = 0
            ORDER BY CAST(content.key AS INTEGER) DESC LIMIT 1
            """, bindings: [messageID, id]
          ).first?["tail"]
        }
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          reply = String(text.suffix(1500))
        }
      }
      return WorkItem(
        source: .openCode, id: id,
        project: URL(fileURLWithPath: directory).lastPathComponent,
        title: session["title"] ?? "OpenCode", status: status,
        updated: Date(timeIntervalSince1970: milliseconds / 1000), reply: reply, url: nil,
        requestID: message?["id"].map { "message:\($0)" }
          ?? (currentIdle ? session["time_idle"].map { "idle:\($0)" } : nil),
        workspaces: [directory])
    }
  }

  private static func idleStatus(
    outcome: String?, idle: Double?, busy: Double, viewed: Double?, now: Double,
    matchesMessage: Bool
  ) -> WorkStatus {
    guard let idle, idle >= busy, matchesMessage else { return .unknown }
    switch outcome {
    case "succeeded":
      let recent = now >= idle && now - idle < 86_400_000
      return recent && viewed.map { idle > $0 } == true ? .unread : .ended
    case "interrupted":
      return .ended
    case "failed" where now >= idle && now - idle < 86_400_000:
      return .blocked
    default:
      return .unknown
    }
  }

  private static func timestamp(_ value: String?) -> Double? {
    guard let value, let number = Double(value), number.isFinite, number > 0 else { return nil }
    return number
  }

  private static func isCompletedAssistant(_ message: [String: String]?) -> Bool {
    message?["type"] == "assistant" && timestamp(message?["completed"]) != nil
      && message?["finish"] == "stop" && (message?["error"] == nil || message?["error"] == "null")
  }
}
