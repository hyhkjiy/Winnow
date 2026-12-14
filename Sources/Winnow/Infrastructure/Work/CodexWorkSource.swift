import Foundation

enum CodexWorkSource {
  static func load(home: URL, includeReplies: Bool, history query: WorkHistoryQuery? = nil) throws
    -> [WorkItem]
  {
    let directory = home.appendingPathComponent(".codex")
    guard
      FileManager.default.fileExists(
        atPath: directory.appendingPathComponent("state_5.sqlite").path)
    else { return [] }
    let state = try WorkDatabase(url: directory.appendingPathComponent("state_5.sqlite"))
    let select = """
      SELECT id, cwd, name, updated_at,
             first_unread_turn IS NOT NULL AS unread
      FROM threads LEFT JOIN thread_read_receipts ON thread_id = id
      WHERE archived = 0 AND source = 'vscode' AND attached_thread_parent_id IS NULL
        AND originator IN ('Codex Desktop', 'codex_work_desktop')
      """
    let threads =
      try query.map {
        try $0.rows(
          in: state, select: select, id: "id", title: "name", workspace: "cwd",
          order: "updated_at DESC, id")
      } ?? state.rows(select + " ORDER BY updated_at DESC LIMIT 30")
    let history =
      query == nil
      ? try? WorkDatabase(
        url: directory.appendingPathComponent("thread_history_1.sqlite")) : nil
    return threads.compactMap { row in
      guard let id = row["id"], UUID(uuidString: id) != nil,
        let timestamp = row["updated_at"].flatMap(TimeInterval.init)
      else { return nil }
      let updated = Date(timeIntervalSince1970: timestamp)
      let turn = try? history?.rows(
        """
        SELECT status, turn_id, final_agent_item_id, completed_at FROM thread_turns
        WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1
        """, bindings: [id]
      ).first
      let recent = abs(updated.timeIntervalSinceNow) < 86400
      let status: WorkStatus
      switch turn?["status"] {
      case "completed": status = row["unread"] == "1" ? .unread : .ended
      case "failed" where recent && row["unread"] == "1": status = .blocked
      case "inProgress" where abs(updated.timeIntervalSinceNow) < 120: status = .running
      default: status = .unknown
      }
      var reply: String?
      if includeReplies, recent, turn?["status"] == "completed",
        let completed = turn?["completed_at"].flatMap(TimeInterval.init),
        abs(Date().timeIntervalSince1970 - completed) < 86400,
        let turnID = turn?["turn_id"], let itemID = turn?["final_agent_item_id"]
      {
        reply = try? history?.rows(
          """
          SELECT substr(json_extract(item_json, '$.text'), -1500) AS text FROM thread_items
          WHERE thread_id = ? AND turn_id = ? AND item_id = ? AND item_type = 'agentMessage'
          """, bindings: [id, turnID, itemID]
        ).first?["text"]
      }
      let name = row["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      var item = WorkItem(
        source: .codex, id: id, project: (row["cwd"] as NSString?)?.lastPathComponent ?? "",
        title: name.isEmpty ? "Codex · \(id.suffix(8))" : name, status: status, updated: updated,
        reply: reply, url: URL(string: "codex://threads/\(id)"),
        requestID: turn?["turn_id"].map {
          "turn:\($0):\(turn?["final_agent_item_id"] ?? "pending")"
        }, workspaces: [row["cwd"] ?? ""])
      item.hasUnreadResult = row["unread"] == "1"
      return item
    }
  }
}
