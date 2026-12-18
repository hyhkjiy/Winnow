import Foundation

enum CodexWorkSource {
  static func openDatabase(at url: URL, allowSnapshot: Bool) throws -> WorkDatabase {
    do {
      let database = try WorkDatabase(url: url)
      _ = try database.rows("SELECT 1 FROM sqlite_master LIMIT 1")
      return database
    } catch let failure as WorkDatabase.Failure where failure.canRetryWithSnapshot {
      if let immutable = try WorkDatabase.openImmutableIfCheckpointed(at: url) {
        return immutable
      }
      if allowSnapshot {
        return try WorkDatabase(snapshotOf: url)
      }
      throw failure
    }
  }

  static func load(home: URL, includeReplies: Bool, history query: WorkHistoryQuery? = nil) throws
    -> [WorkItem]
  {
    let directory = home.appendingPathComponent(".codex")
    let stateURL = directory.appendingPathComponent("state_5.sqlite")
    guard FileManager.default.fileExists(atPath: stateURL.path) else { return [] }
    let beforeVersion = try? WorkDatabase.version(of: stateURL)
    do {
      return try loadWithState(
        state: try openDatabase(at: stateURL, allowSnapshot: true),
        directory: directory,
        includeReplies: includeReplies,
        history: query)
    } catch is WorkDatabase.Failure
      where beforeVersion != nil && (try? WorkDatabase.version(of: stateURL)) != beforeVersion
    {
      return try loadWithState(
        state: try openDatabase(at: stateURL, allowSnapshot: true),
        directory: directory,
        includeReplies: includeReplies,
        history: query)
    }
  }

  private static func loadWithState(
    state: WorkDatabase,
    directory: URL,
    includeReplies: Bool,
    history query: WorkHistoryQuery?
  ) throws -> [WorkItem] {
    let threadColumns = Set(
      try state.rows("PRAGMA table_info(threads)").compactMap { $0["name"] })
    let gitBranchColumn = threadColumns.contains("git_branch") ? ", git_branch" : ""
    let gitOriginColumn = threadColumns.contains("git_origin_url") ? ", git_origin_url" : ""
    let titleColumn = threadColumns.contains("title") ? ", title" : ""
    let select = """
      SELECT id, cwd, name, updated_at, source,
             first_unread_turn IS NOT NULL AS unread\(gitBranchColumn)\(gitOriginColumn)\(titleColumn)
      FROM threads LEFT JOIN thread_read_receipts ON thread_id = id
      WHERE archived = 0 AND attached_thread_parent_id IS NULL
        AND (
          (source = 'vscode' AND originator IN ('Codex Desktop', 'codex_work_desktop'))
          OR source = 'cli'
        )
      """
    let threads =
      try query.map {
        try $0.rows(
          in: state, select: select, id: "id", title: "name", workspace: "cwd",
          order: "updated_at DESC, id")
      } ?? state.rows(select + " ORDER BY updated_at DESC LIMIT 30")
    let projectNames = loadProjectNames(in: state)
    let history =
      query == nil
      ? try? openDatabase(
        at: directory.appendingPathComponent("thread_history_1.sqlite"),
        allowSnapshot: false) : nil
    let historyTurnColumns =
      (try? history?.rows("PRAGMA table_info(thread_turns)").compactMap { $0["name"] }) ?? []
    let errorColumn = Set(historyTurnColumns).contains("error_json") ? ", error_json" : ""
    return threads.compactMap { row in
      guard let id = row["id"], UUID(uuidString: id) != nil,
        let timestamp = row["updated_at"].flatMap(TimeInterval.init)
      else { return nil }
      let updated = Date(timeIntervalSince1970: timestamp)
      let turn = try? history?.rows(
        """
        SELECT status, turn_id, final_agent_item_id, completed_at\(errorColumn) FROM thread_turns
        WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1
        """, bindings: [id]
      ).first
      let recent = abs(updated.timeIntervalSinceNow) < 86400
      let status: WorkStatus
      switch turn?["status"] {
      case "completed": status = row["unread"] == "1" ? .unread : .ended
      case "failed" where recent && row["unread"] == "1": status = .blocked
      case "inProgress" where abs(updated.timeIntervalSinceNow) < 900: status = .running
      default: status = .unknown
      }
      var statusReason: String?
      if turn?["status"] == "failed" {
        statusReason = parseErrorMessage(turn?["error_json"])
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
      let cwd = row["cwd"] ?? ""
      let (project, workspaces) = resolveProject(
        cwd: cwd, gitOriginURL: row["git_origin_url"], projectNames: projectNames)
      let branch = row["git_branch"]?.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = row["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let fallbackTitle = row["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let resolvedTitle = !name.isEmpty ? name : (!fallbackTitle.isEmpty ? fallbackTitle : "Codex · \(id.suffix(8))")
      let isCLI = row["source"] == "cli"
      var item = WorkItem(
        source: .codex, id: id, project: project,
        title: resolvedTitle, status: status, updated: updated,
        reply: reply, url: isCLI ? nil : URL(string: "codex://threads/\(id)"),
        requestID: turn?["turn_id"].map {
          "turn:\($0):\(turn?["final_agent_item_id"] ?? "pending")"
        }, workspaces: workspaces,
        statusReason: statusReason,
        gitBranch: branch?.isEmpty == false ? branch : nil,
        isCLI: isCLI)
      item.hasUnreadResult = row["unread"] == "1"
      return item
    }
  }

  static func parseErrorMessage(_ raw: String?) -> String? {
    guard let raw, let data = raw.data(using: .utf8),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    for key in ["message", "additionalDetails"] {
      if let text = (json[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !text.isEmpty
      {
        return text.count > 280 ? String(text.prefix(280)) + "…" : text
      }
    }
    return nil
  }

  private static func loadProjectNames(in state: WorkDatabase) -> [String: String] {
    guard
      let tables = try? state.rows(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('projects', 'project_roots')"
      ),
      Set(tables.compactMap { $0["name"] }).isSuperset(of: ["projects", "project_roots"]),
      let rows = try? state.rows(
        "SELECT p.name AS name, r.path AS path FROM project_roots r JOIN projects p ON r.project_id = p.id"
      )
    else { return [:] }
    var map: [String: String] = [:]
    for row in rows {
      guard let rawPath = row["path"], let name = row["name"]?.trimmingCharacters(in: .whitespacesAndNewlines),
        !name.isEmpty, let standardized = WorkAssociationWorkspace.localURL(rawPath)?.path
      else { continue }
      map[standardized] = name
    }
    return map
  }

  private static func resolveProject(
    cwd: String, gitOriginURL: String?, projectNames: [String: String]
  ) -> (project: String, workspaces: [String]) {
    guard !cwd.isEmpty else { return ("", [""]) }
    let standardizedCwd = WorkAssociationWorkspace.localURL(cwd)?.path ?? cwd
    let repoRoot = WorkAssociationWorkspace.repositoryRoot(for: cwd)
    let workspaces: [String] =
      if let repoRoot, repoRoot.path != standardizedCwd {
        [cwd, repoRoot.path]
      } else {
        [cwd]
      }
    if let repoRoot, let mapped = projectNames[repoRoot.path], !mapped.isEmpty {
      return (mapped, workspaces)
    }
    if let mapped = projectNames[standardizedCwd], !mapped.isEmpty {
      return (mapped, workspaces)
    }
    if let repoRoot, repoRoot.path != standardizedCwd, !repoRoot.lastPathComponent.isEmpty {
      return (repoRoot.lastPathComponent, workspaces)
    }
    if cwd.contains("/.codex/worktrees/"), let origin = gitOriginURL,
      let originName = repoName(fromOriginURL: origin)
    {
      return (originName, workspaces)
    }
    return ((cwd as NSString).lastPathComponent, workspaces)
  }

  private static func repoName(fromOriginURL origin: String) -> String? {
    let trimmed = origin.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let withoutSuffix = trimmed.hasSuffix(".git") ? String(trimmed.dropLast(4)) : trimmed
    let lastSegment = withoutSuffix.split(whereSeparator: { $0 == "/" || $0 == ":" }).last
    let name = lastSegment.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return name.isEmpty ? nil : name
  }
}
