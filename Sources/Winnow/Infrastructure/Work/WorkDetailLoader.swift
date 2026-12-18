import Foundation

struct WorkDetailSnapshot: Equatable, Sendable {
  var excerpt: String? = nil
  var excerptLabel: String = "最近输出"
  var errorMessage: String? = nil
  var note: String? = nil
}

enum WorkDetailLoader {
  private static let maxTailBytes = 65_536

  static func load(
    for item: WorkItem, home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> WorkDetailSnapshot {
    switch item.source {
    case .codex:
      loadCodex(item: item, home: home)
    case .openCode:
      loadOpenCode(item: item, home: home)
    case .antigravity:
      loadAntigravity(item: item, home: home)
    case .bosun:
      WorkDetailSnapshot(
        excerpt: nil,
        excerptLabel: "最近输出",
        errorMessage: nonEmpty(item.statusReason),
        note: nil)
    case .claudeCode:
      ClaudeWorkSource.loadDetail(for: item, home: home)
    case .geminiCLI:
      GeminiWorkSource.loadDetail(for: item, home: home)
    }
  }

  private static func loadCodex(item: WorkItem, home: URL) -> WorkDetailSnapshot {
    let directory = home.appendingPathComponent(".codex")
    let historyURL = directory.appendingPathComponent("thread_history_1.sqlite")
    var errorMessage = nonEmpty(item.statusReason)
    var excerpt: String?
    var label = "最近输出"

    if (try? WorkDatabase.exists(at: historyURL)) == true,
      let history = try? CodexWorkSource.openDatabase(at: historyURL, allowSnapshot: false)
    {
      let turnColumns = Set(
        (try? history.rows("PRAGMA table_info(thread_turns)").compactMap { $0["name"] }) ?? [])
      let errorCol = turnColumns.contains("error_json") ? ", error_json" : ""
      let turn = try? history.rows(
        """
        SELECT status, turn_id, final_agent_item_id\(errorCol) FROM thread_turns
        WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1
        """, bindings: [item.id]
      ).first
      if errorMessage == nil, turn?["status"] == "failed" {
        errorMessage = CodexWorkSource.parseErrorMessage(turn?["error_json"])
      }
      if let turnID = turn?["turn_id"], let itemID = turn?["final_agent_item_id"],
        let text = try? history.rows(
          """
          SELECT substr(json_extract(item_json, '$.text'), -1500) AS text FROM thread_items
          WHERE thread_id = ? AND turn_id = ? AND item_id = ? AND item_type = 'agentMessage'
          """, bindings: [item.id, turnID, itemID]
        ).first?["text"],
        let trimmed = nonEmpty(text)
      {
        excerpt = String(trimmed.suffix(1500))
        label = "最近回复"
      } else if let text = try? history.rows(
        """
        SELECT substr(json_extract(item_json, '$.text'), -1500) AS text FROM thread_items
        WHERE thread_id = ? AND item_type = 'agentMessage'
        ORDER BY rollout_ordinal DESC LIMIT 1
        """, bindings: [item.id]
      ).first?["text"],
        let trimmed = nonEmpty(text)
      {
        excerpt = String(trimmed.suffix(1500))
        label = "最近回复"
      }
    }

    if excerpt == nil {
      let stateURL = directory.appendingPathComponent("state_5.sqlite")
      if (try? WorkDatabase.exists(at: stateURL)) == true,
        let state = try? CodexWorkSource.openDatabase(at: stateURL, allowSnapshot: false)
      {
        let columns = Set(
          (try? state.rows("PRAGMA table_info(threads)").compactMap { $0["name"] }) ?? [])
        if columns.contains("preview"),
          let preview = try? state.rows(
            "SELECT substr(preview, 1, 1500) AS preview FROM threads WHERE id = ?",
            bindings: [item.id]
          ).first?["preview"],
          let trimmed = nonEmpty(preview)
        {
          excerpt = trimmed
          label = "会话预览"
        }
      }
    }

    return WorkDetailSnapshot(
      excerpt: excerpt, excerptLabel: label, errorMessage: errorMessage,
      note: excerpt == nil && errorMessage == nil ? "暂无可读的最近输出。" : nil)
  }

  private static func loadOpenCode(item: WorkItem, home: URL) -> WorkDetailSnapshot {
    let url = home.appendingPathComponent(".local/share/opencode/opencode.db")
    guard (try? WorkDatabase.exists(at: url)) == true,
      let database = try? WorkDatabase(url: url)
    else {
      return WorkDetailSnapshot(
        errorMessage: nonEmpty(item.statusReason), note: "无法读取 OpenCode 本地记录。")
    }
    let tables = Set(
      (try? database.rows(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('session_message', 'session_part')"
      ).compactMap { $0["name"] }) ?? [])
    guard tables.contains("session_message") else {
      return WorkDetailSnapshot(
        errorMessage: nonEmpty(item.statusReason), note: "暂无可读的最近输出。")
    }
    let assistant = try? database.rows(
      """
      SELECT id,
        CASE WHEN json_valid(data) THEN json_extract(data, '$.error') END AS error_json
      FROM session_message
      WHERE session_id = ? AND type = 'assistant'
      ORDER BY seq DESC LIMIT 1
      """, bindings: [item.id]
    ).first
    var errorMessage = nonEmpty(item.statusReason)
    if errorMessage == nil, let rawError = assistant?["error_json"] {
      errorMessage = parseOpenCodeError(rawError)
    }
    var excerpt: String?
    if let messageID = assistant?["id"] {
      if tables.contains("session_part"),
        let text = try? database.rows(
          """
          SELECT substr(json_extract(data, '$.text'), -1500) AS tail FROM session_part
          WHERE message_id = ? AND session_id = ? AND json_valid(data)
            AND type = 'text'
            AND json_type(data, '$.text') = 'text'
            AND coalesce(json_extract(data, '$.synthetic'), 0) = 0
            AND coalesce(json_extract(data, '$.ignored'), 0) = 0
          ORDER BY ordinal DESC LIMIT 1
          """, bindings: [messageID, item.id]
        ).first?["tail"],
        let trimmed = nonEmpty(text)
      {
        excerpt = String(trimmed.suffix(1500))
      }
      if excerpt == nil,
        let text = try? database.rows(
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
          """, bindings: [messageID, item.id]
        ).first?["tail"],
        let trimmed = nonEmpty(text)
      {
        excerpt = String(trimmed.suffix(1500))
      }
    }
    return WorkDetailSnapshot(
      excerpt: excerpt, excerptLabel: "最近回复", errorMessage: errorMessage,
      note: excerpt == nil && errorMessage == nil ? "暂无可读的最近输出。" : nil)
  }

  private static func loadAntigravity(item: WorkItem, home: URL) -> WorkDetailSnapshot {
    let id = item.id
    guard !id.isEmpty, !id.contains("/"), !id.contains("\\"), id != ".", id != ".." else {
      return WorkDetailSnapshot(note: "会话标识无效，无法读取详情。")
    }
    let transcript =
      home
      .appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
      .appendingPathComponent(id, isDirectory: true)
      .appendingPathComponent(".system_generated/logs/transcript.jsonl")

    var errorMessage = nonEmpty(item.statusReason)
    var excerpt: String?
    var label = "最近回复"

    if let lines = readTailLines(of: transcript) {
      var sawUserInput = false
      for line in lines.reversed() {
        guard let data = line.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { continue }
        let type = obj["type"] as? String ?? ""
        let status = obj["status"] as? String ?? ""
        if type == "USER_INPUT" {
          sawUserInput = true
        }
        if errorMessage == nil, !sawUserInput,
          type == "ERROR_MESSAGE" || status == "ERROR" || obj["error"] != nil
        {
          if let err = extractAntigravityError(from: obj) {
            errorMessage = err
          }
        }
        if excerpt == nil, type == "PLANNER_RESPONSE",
          let content = nonEmpty(obj["content"] as? String)
        {
          excerpt = String(content.suffix(1500))
        }
        if excerpt != nil && (errorMessage != nil || sawUserInput) {
          break
        }
      }
    }

    if excerpt == nil {
      let dbURL = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
      if (try? WorkDatabase.exists(at: dbURL)) == true {
        let preview = readAntigravityPreview(dbURL: dbURL, id: id)
        if let preview {
          excerpt = String(preview.prefix(1500))
          label = "会话预览"
        }
      }
    }

    return WorkDetailSnapshot(
      excerpt: excerpt, excerptLabel: label, errorMessage: errorMessage,
      note: excerpt == nil && errorMessage == nil ? "暂无可读的最近输出。" : nil)
  }

  private static func readAntigravityPreview(dbURL: URL, id: String) -> String? {
    func query(_ database: WorkDatabase) -> String? {
      let columns = Set(
        (try? database.rows("PRAGMA table_info(conversation_summaries)").compactMap { $0["name"] })
          ?? [])
      guard columns.contains("preview") else { return nil }
      return nonEmpty(
        try? database.rows(
          "SELECT substr(preview, 1, 1500) AS preview FROM conversation_summaries WHERE conversation_id = ?",
          bindings: [id]
        ).first?["preview"])
    }
    do {
      return query(try WorkDatabase(url: dbURL))
    } catch let failure as WorkDatabase.Failure where failure.canRetryWithSnapshot {
      return (try? WorkDatabase(snapshotOf: dbURL)).flatMap(query)
    } catch {
      return nil
    }
  }

  private static func readTailLines(of url: URL) -> [String]? {
    guard FileManager.default.fileExists(atPath: url.path),
      let handle = try? FileHandle(forReadingFrom: url)
    else { return nil }
    defer { try? handle.close() }
    guard let end = try? handle.seekToEnd() else { return nil }
    let offset = end > UInt64(maxTailBytes) ? end - UInt64(maxTailBytes) : 0
    if (try? handle.seek(toOffset: offset)) == nil { return nil }
    guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
    var text = String(decoding: data, as: UTF8.self)
    if offset > 0, let firstNewline = text.firstIndex(of: "\n") {
      text = String(text[text.index(after: firstNewline)...])
    }
    return text.components(separatedBy: .newlines).filter {
      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }

  private static func parseOpenCodeError(_ raw: String) -> String? {
    if let data = raw.data(using: .utf8),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
      if let nested = json["data"] as? [String: Any], let msg = nonEmpty(nested["message"] as? String)
      {
        return bound(msg, limit: 400)
      }
      for key in ["message", "name"] {
        if let msg = nonEmpty(json[key] as? String) { return bound(msg, limit: 400) }
      }
    }
    return nonEmpty(raw).map { bound($0, limit: 400) }
  }

  private static func extractAntigravityError(from obj: [String: Any]) -> String? {
    if let errDict = obj["error"] as? [String: Any] {
      for key in ["message", "userErrorMessage", "details"] {
        if let msg = nonEmpty(errDict[key] as? String) { return bound(msg, limit: 400) }
      }
    }
    if let errStr = nonEmpty(obj["error"] as? String) {
      return bound(errStr, limit: 400)
    }
    if let content = nonEmpty(obj["content"] as? String) {
      return bound(content, limit: 400)
    }
    return nil
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    return trimmed
  }

  private static func bound(_ text: String, limit: Int) -> String {
    text.count > limit ? String(text.prefix(limit)) + "…" : text
  }
}
