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
          AND name IN ('session_v2', 'session_message', 'session_part', 'project')
        """
      ).compactMap { $0["name"] })
    guard tables.contains("session_v2") else {
      if query != nil { throw CocoaError(.fileReadCorruptFile) }
      return []
    }
    let sessionColumns = Set(
      try database.rows("PRAGMA table_info(session_v2)").compactMap { $0["name"] })
    let joinProject = tables.contains("project") && sessionColumns.contains("project_id")
    let suspendedColumn =
      sessionColumns.contains("time_suspended")
      ? (joinProject ? "s.time_suspended" : "time_suspended")
      : "NULL AS time_suspended"
    let select =
      joinProject
      ? """
      SELECT s.id, s.directory, s.title, s.time_updated, s.idle_outcome,
        s.time_idle, s.time_busy, s.time_viewed, \(suspendedColumn),
        p.worktree AS project_worktree, p.name AS project_name
      FROM session_v2 s LEFT JOIN project p ON s.project_id = p.id
      WHERE s.parent_id IS NULL AND s.time_archived IS NULL
      """
      : """
      SELECT id, directory, title, time_updated, idle_outcome,
        time_idle, time_busy, time_viewed, \(suspendedColumn),
        NULL AS project_worktree, NULL AS project_name
      FROM session_v2
      WHERE parent_id IS NULL AND time_archived IS NULL
      """
    let sessions =
      try query.map {
        if joinProject {
          return try $0.rows(
            in: database, select: select, id: "s.id", title: "s.title",
            workspace:
              "coalesce(s.directory, '') || ' ' || coalesce(p.worktree, '') || ' ' || coalesce(p.name, '')",
            order: "s.time_updated DESC, s.id DESC")
        }
        return try $0.rows(
          in: database, select: select, id: "id", title: "title", workspace: "directory",
          order: "time_updated DESC, id DESC")
      }
      ?? database.rows(
        select
          + (joinProject
            ? " ORDER BY s.time_updated DESC, s.id DESC LIMIT 30"
            : " ORDER BY time_updated DESC, id DESC LIMIT 30"))
    let now = Date().timeIntervalSince1970 * 1000
    return try sessions.compactMap { session in
      guard let id = session["id"], let directory = session["directory"],
        let rawUpdated = session["time_updated"],
        let milliseconds = Double(rawUpdated), milliseconds.isFinite
      else { return nil }
      let idle = timestamp(session["time_idle"])
      let busy = timestamp(session["time_busy"]) ?? 0
      let viewed = timestamp(session["time_viewed"])
      let suspended = timestamp(session["time_suspended"])
      let outcome = session["idle_outcome"]
      let (project, workspaces) = resolveProject(
        directory: directory, worktree: session["project_worktree"],
        projectName: session["project_name"])
      let url = sessionURL(for: id)
      if query != nil {
        let status = idleStatus(
          outcome: outcome, idle: idle, busy: busy, viewed: viewed, suspended: suspended,
          updated: milliseconds, now: now, matchesMessage: true)
        var item = WorkItem(
          source: .openCode, id: id,
          project: project,
          title: session["title"] ?? "OpenCode", status: status,
          updated: Date(timeIntervalSince1970: milliseconds / 1000), url: url,
          workspaces: workspaces)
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
        outcome: outcome, idle: idle, busy: busy, viewed: viewed, suspended: suspended,
        updated: milliseconds, now: now, matchesMessage: idleMatchesMessage)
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
        project: project,
        title: session["title"] ?? "OpenCode", status: status,
        updated: Date(timeIntervalSince1970: milliseconds / 1000), reply: reply, url: url,
        requestID: message?["id"].map { "message:\($0)" }
          ?? (currentIdle ? session["time_idle"].map { "idle:\($0)" } : nil),
        workspaces: workspaces)
    }
  }

  static func sessionURL(for id: String) -> URL? {
    guard id.hasPrefix("ses"), id.count <= 256, !id.contains("..") else { return nil }
    let allowed = id.utf8.allSatisfy { byte in
      (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        || byte == 0x2E || byte == 0x5F || byte == 0x2D
    }
    guard allowed else { return nil }
    return URL(string: "opencode://session/\(id)")
  }

  private static func resolveProject(
    directory: String, worktree: String?, projectName: String?
  ) -> (project: String, workspaces: [String]) {
    let trimmedName = projectName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let trimmedWorktree = worktree?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let workspaces =
      !trimmedWorktree.isEmpty && trimmedWorktree != "/" && trimmedWorktree != directory
      ? [directory, trimmedWorktree] : [directory]
    if !trimmedName.isEmpty {
      return (trimmedName, workspaces)
    }
    if !trimmedWorktree.isEmpty, trimmedWorktree != "/" {
      let name = URL(fileURLWithPath: trimmedWorktree).lastPathComponent
      if !name.isEmpty, name != "/" { return (name, workspaces) }
    }
    let dirName = URL(fileURLWithPath: directory).lastPathComponent
    return (dirName.isEmpty || dirName == "/" ? "OpenCode" : dirName, workspaces)
  }

  private static func idleStatus(
    outcome: String?, idle: Double?, busy: Double, viewed: Double?, suspended: Double?,
    updated: Double, now: Double, matchesMessage: Bool
  ) -> WorkStatus {
    if let idle, idle >= busy, matchesMessage {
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
    let notSuspended = suspended.map { $0 < busy } ?? true
    let activeRecent = now >= busy && (now - max(busy, updated)) < 3_600_000
    if busy > 0, idle.map({ busy > $0 }) ?? true, notSuspended, activeRecent {
      return .running
    }
    return .unknown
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
