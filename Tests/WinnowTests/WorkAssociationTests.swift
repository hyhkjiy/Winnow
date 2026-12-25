import Foundation
import SQLite3
import XCTest

@testable import Winnow

final class WorkAssociationTests: XCTestCase {
  private var home: URL!

  override func setUpWithError() throws {
    home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: home)
  }

  func testExplicitNativeIDFindsOldTargetAndKeepsSameTitleSessionsIndependent() throws {
    let task = try makeTask()
    let oldID = UUID().uuidString
    let latestID = UUID().uuidString
    try historyDatabase()
    for index in 0..<37 {
      let id = index == 0 ? oldID : (index == 36 ? latestID : UUID().uuidString)
      try insertCodex(id: id, directory: task.workspaces[0], timestamp: index)
    }
    try writeEvents(task, sessions: [session("codex", oldID)])
    let before = try ledgerBytes(task)
    XCTAssertFalse(
      try CodexWorkSource.load(home: home, includeReplies: false).contains { $0.id == oldID })
    let result = WorkAssociationSearch.load(task: task, home: home, disabled: [])
    let association = try XCTUnwrap(result.associations.first)
    XCTAssertEqual(result.associations.count, 1)
    XCTAssertEqual(association.target?.nativeID, oldID)
    XCTAssertEqual(association.target?.source, .codex)
    XCTAssertEqual(association.target?.url?.absoluteString, "codex://threads/" + oldID)
    XCTAssertEqual(association.target?.factStatus, .unknown)
    XCTAssertEqual(task.factStatus, .review)
    XCTAssertNil(association.target?.reply)
    XCTAssertEqual(try ledgerBytes(task), before, "Lookup must not alter task or event files")
    XCTAssertEqual(try CodexWorkSource.load(home: home, includeReplies: false).count, 30)
  }

  func testMultipleSessionsDeduplicateByProviderAndIDAndExplainMissingIDs() throws {
    let task = try makeTask()
    let first = session("codex", "first")
    try writeEvents(
      task,
      sessions: [
        first, first, session("opencode", "first"),
        ["provider": "codex", "source": "mcp_meta"],
      ])
    let references = BosunSessionReferences.load(task: task, home: home)
    XCTAssertEqual(references.references.map(\.id), ["codex/first", "opencode/first"])
    XCTAssertEqual(references.references.first?.eventCount, 2)
    XCTAssertTrue(references.references.first?.evidence.contains("任务操作记录") == true)
    XCTAssertTrue(references.warnings.contains { $0.contains("缺失或无效") })
    let result = WorkAssociationSearch.load(
      task: task, home: home, disabled: [],
      search: { source, _, _ in
        var target = self.target(source: source, id: "first", workspace: task.workspaces[0])
        target.status = source == .codex ? .running : .ended
        return WorkHistoryResult(items: [target], coverage: "fixture")
      })
    XCTAssertEqual(result.associations.compactMap { $0.target?.factStatus }, [.running, .ended])
    XCTAssertTrue(result.associations.allSatisfy { $0.limitation.contains("仅可打开来源应用") })
  }

  func testRecentActorFallbackNeverUsesMCPOrHostSessionAsNativeID() throws {
    let task = try makeTask()
    try writeSnapshot(task, version: 1, lastSession: session("codex", "native-id"))
    let file = snapshotURL(task)
    var text = try String(contentsOf: file, encoding: .utf8)
    text = text.replacingOccurrences(
      of: "  session_id: mcp-transport", with: "  session_id: transport-only")
    // host_session_id belongs inside client_session, not to the MCP actor identity.
    text = text.replacingOccurrences(
      of: "    source: mcp_meta", with: "    host_session_id: host-only\n    source: client_env")
    try text.write(to: file, atomically: true, encoding: .utf8)
    let result = BosunSessionReferences.load(task: task, home: home)
    XCTAssertEqual(result.references.map(\.nativeID), ["native-id"])
    XCTAssertEqual(result.references.first?.eventCount, 0)
    XCTAssertTrue(result.references.first?.evidence.contains("仅最近操作者") == true)
    XCTAssertTrue(result.references.first?.origins.contains("client_env") == true)
    XCTAssertFalse(result.warnings.isEmpty)
    try writeSnapshot(task, version: 1, lastSession: nil)
    try (String(contentsOf: file, encoding: .utf8) + "last_actor:\n  session_id: transport-only\n")
      .write(to: file, atomically: true, encoding: .utf8)
    XCTAssertTrue(BosunSessionReferences.load(task: task, home: home).references.isEmpty)
  }

  func testSameTaskNumberInDifferentWorkspacesNeverSharesReferences() throws {
    let first = try makeTask(path: "alpha/shared", workspace: "workspace:alpha")
    let second = try makeTask(path: "beta/shared", workspace: "workspace:beta")
    try writeEvents(first, sessions: [session("codex", "alpha-session")])
    try writeEvents(second, sessions: [session("codex", "beta-session")])
    XCTAssertEqual(
      BosunSessionReferences.load(task: first, home: home).references.map(\.nativeID),
      ["alpha-session"])
    XCTAssertEqual(
      BosunSessionReferences.load(task: second, home: home).references.map(\.nativeID),
      ["beta-session"])
    var forged = first
    forged.workspaceKey = second.workspaceKey
    let result = BosunSessionReferences.load(task: forged, home: home)
    XCTAssertTrue(result.references.isEmpty)
    XCTAssertTrue(result.warnings.contains { $0.contains("身份冲突") })
    forged = first
    forged.workspaces = second.workspaces
    XCTAssertTrue(BosunSessionReferences.load(task: forged, home: home).references.isEmpty)
  }

  func testUnknownProviderDisabledSourcesAndMissingTargetsStayVisibleAsLimitations() throws {
    let task = try makeTask()
    try writeEvents(task, sessions: [session("codex", "native"), session("unrecognized", "other")])
    var calls = 0
    let disabled = WorkAssociationSearch.load(
      task: task, home: home, disabled: [.codex],
      search: { _, _, _ in
        calls += 1
        return WorkHistoryResult(items: [], coverage: "limited")
      })
    XCTAssertEqual(calls, 0)
    XCTAssertEqual(disabled.associations.count, 2)
    XCTAssertTrue(disabled.associations[0].limitation.contains("来源已关闭"))
    XCTAssertTrue(disabled.associations[1].limitation.contains("提供方未知"))
    XCTAssertTrue(disabled.associations.allSatisfy { $0.target == nil })
    let missing = WorkAssociationSearch.load(
      task: task, home: home, disabled: [],
      search: { _, _, _ in
        calls += 1
        return WorkHistoryResult(items: [], coverage: "仅顶层非归档会话")
      })
    XCTAssertEqual(calls, 1)
    XCTAssertTrue(missing.associations[0].limitation.contains("可读历史范围"))
    XCTAssertTrue(missing.associations[0].limitation.contains("仅顶层非归档"))
    let failed = WorkAssociationSearch.load(
      task: task, home: home, disabled: [],
      search: { _, _, _ in
        throw CocoaError(.fileReadNoPermission)
      })
    XCTAssertTrue(failed.associations[0].limitation.contains("暂不可用"))
    let bosunOff = WorkAssociationSearch.load(
      task: task, home: home, disabled: [.bosun],
      search: { _, _, _ in
        XCTFail("Disabled Bosun must not read session sources")
        return WorkHistoryResult(items: [], coverage: "")
      })
    XCTAssertTrue(bosunOff.associations.isEmpty)
  }

  func testTitleDirectoryAndIdentityConflictsCannotCreateAssociation() throws {
    let task = try makeTask()
    try writeEvents(task, sessions: [session("codex", "exact")])
    let sameTitle = target(source: .codex, id: "different-id", workspace: task.workspaces[0])
    let titleOnly = WorkAssociationSearch.load(
      task: task, home: home, disabled: [],
      search: { _, _, _ in
        WorkHistoryResult(items: [sameTitle], coverage: "fixture")
      })
    XCTAssertNil(titleOnly.associations.first?.target)
    let wrongProject = target(
      source: .codex, id: "exact", workspace: home.appendingPathComponent("other/shared").path)
    let conflicting = WorkAssociationSearch.load(
      task: task, home: home, disabled: [],
      search: { _, _, _ in
        WorkHistoryResult(items: [wrongProject], coverage: "fixture")
      })
    XCTAssertNil(conflicting.associations.first?.target)
    XCTAssertTrue(conflicting.associations.first?.limitation.contains("项目归属") == true)
    let correct = target(source: .codex, id: "exact", workspace: task.workspaces[0])
    let duplicateIdentity = WorkAssociationSearch.load(
      task: task, home: home, disabled: [],
      search: { _, _, _ in
        WorkHistoryResult(items: [correct, wrongProject], coverage: "fixture")
      })
    XCTAssertNil(duplicateIdentity.associations.first?.target)
    XCTAssertTrue(duplicateIdentity.associations.first?.limitation.contains("身份冲突") == true)
  }

  func testLinkedWorktreeAndFileURIsMatchRepositoryButNestedRepositoryDoesNot() throws {
    let task = try makeTask()
    let repository = URL(fileURLWithPath: task.workspaces[0])
    let common = repository.appendingPathComponent(".git")
    let checkout = home.appendingPathComponent("linked-checkout")
    try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
    let worktreeGit = common.appendingPathComponent("worktrees/linked")
    try FileManager.default.createDirectory(at: worktreeGit, withIntermediateDirectories: true)
    try "../..\n".write(
      to: worktreeGit.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
    try "gitdir: \(worktreeGit.path)\n".write(
      to: checkout.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    let child = checkout.appendingPathComponent("Sources")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    XCTAssertTrue(
      WorkAssociationWorkspace.matches(
        task: task,
        session: target(source: .codex, id: "id", workspace: child.absoluteString)))
    let nested = repository.appendingPathComponent("nested/.git")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    XCTAssertFalse(
      WorkAssociationWorkspace.matches(
        task: task,
        session: target(
          source: .codex, id: "id", workspace: nested.deletingLastPathComponent().path)))
    XCTAssertFalse(
      WorkAssociationWorkspace.matches(
        task: task,
        session: target(source: .antigravity, id: "id", workspace: "https://example.test/shared")))
  }

  func testBrokenEventHistoryCannotImportAnotherTaskSession() throws {
    let task = try makeTask()
    try writeEvents(task, sessions: [session("codex", "valid"), session("codex", "foreign")])
    let event = ledger(task).appendingPathComponent("events/\(task.nativeID)/2.json")
    var payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: event)) as? [String: Any])
    payload["task_id"] = "OTHER-TASK"
    try JSONSerialization.data(withJSONObject: payload).write(to: event)
    try writeSnapshot(task, version: 2, lastSession: session("codex", "recent"))
    let result = BosunSessionReferences.load(task: task, home: home)
    XCTAssertEqual(result.references.map(\.nativeID), ["recent"])
    XCTAssertEqual(result.references.first?.eventCount, 0)
    XCTAssertFalse(result.warnings.isEmpty)
  }

  func testStandaloneHistoryStillWorksWhenBosunIsDisabled() throws {
    let task = try makeTask()
    let id = UUID().uuidString
    try historyDatabase()
    try insertCodex(id: id, directory: task.workspaces[0], timestamp: 1)
    let query = try XCTUnwrap(WorkHistoryQuery("s " + id, scope: .sessions))
    XCTAssertEqual(
      try WorkHistorySource.search(.codex, query: query, home: home).items.map(\.nativeID), [id])
    let independent = target(source: .codex, id: id, workspace: task.workspaces[0])
    XCTAssertTrue(
      WorkAssociationSearch.load(task: independent, home: home, disabled: [.bosun]).associations
        .isEmpty)
  }

  func testWorkAssociationFormattingParsesISO8601LastSeen() {
    let standard = WorkAssociationFormatting.formatLastSeen("2026-12-14T08:30:00Z")
    XCTAssertNotEqual(standard, "2026-12-14T08:30:00Z")
    XCTAssertFalse(standard.contains("T08:30:00Z"))

    let fractional = WorkAssociationFormatting.formatLastSeen("2026-12-14T08:30:00.123Z")
    XCTAssertNotEqual(fractional, "2026-12-14T08:30:00.123Z")

    XCTAssertEqual(WorkAssociationFormatting.formatLastSeen("unknown-time"), "unknown-time")
  }

  private func makeTask(path: String = "project", workspace: String = "workspace:test") throws
    -> WorkItem
  {
    let repository = home.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    let task = WorkItem(
      source: .bosun,
      id: "bosun:\(BosunWorkSource.checkoutName(repository)):T-SHARED", project: "Same title",
      title: "Same title", status: .review, updated: Date(timeIntervalSince1970: 100),
      workspaceKey: workspace, workspaces: [repository.path])
    try FileManager.default.createDirectory(
      at: ledger(task).appendingPathComponent("tasks"), withIntermediateDirectories: true)
    return task
  }

  private func target(source: WorkSource, id: String, workspace: String) -> WorkItem {
    WorkItem(
      source: source, id: id, project: "Same title", title: "Same title", status: .unknown,
      updated: Date(timeIntervalSince1970: 100), workspaces: [workspace])
  }

  private func ledger(_ task: WorkItem) -> URL {
    home.appendingPathComponent("Library/Application Support/Bosun/ledger")
      .appendingPathComponent(
        BosunWorkSource.checkoutName(URL(fileURLWithPath: task.workspaces[0]))
      )
      .appendingPathComponent(".taskboard")
  }

  private func snapshotURL(_ task: WorkItem) -> URL {
    ledger(task).appendingPathComponent("tasks/\(task.nativeID).yaml")
  }

  private func session(_ provider: String, _ id: String) -> [String: String] {
    ["provider": provider, "id": id, "source": "mcp_meta"]
  }

  private func writeSnapshot(_ task: WorkItem, version: Int, lastSession: [String: String]?) throws
  {
    var text = """
      schema_version: 1
      id: \(task.nativeID)
      workspace_key: \(task.workspaceKey!)
      version: \(version)
      last_transaction_id: tx-\(version)
      updated_at: 2026-12-14T00:00:00Z
      """ + "\n"
    if let lastSession {
      text += "last_actor:\n  type: agent\n  session_id: mcp-transport\n  client_session:\n"
      for key in ["provider", "id", "source"] {
        if let value = lastSession[key] { text += "    \(key): \(value)\n" }
      }
    }
    try text.write(to: snapshotURL(task), atomically: true, encoding: .utf8)
  }

  private func writeEvents(_ task: WorkItem, sessions: [[String: String]]) throws {
    let directory = ledger(task).appendingPathComponent("events/\(task.nativeID)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for (index, session) in sessions.enumerated() {
      let version = index + 1
      let event: [String: Any] = [
        "schema_version": 1, "transaction_id": "tx-\(version)", "task_id": task.nativeID,
        "before_version": index == 0 ? NSNull() : index, "after_version": version,
        "occurred_at": "2026-12-14T00:00:00Z",
        "actor": ["client_session": session], "body": "not imported",
      ]
      try JSONSerialization.data(withJSONObject: event).write(
        to: directory.appendingPathComponent("\(version).json"))
    }
    try writeSnapshot(task, version: sessions.count, lastSession: sessions.last)
  }

  private func ledgerBytes(_ task: WorkItem) throws -> [String: Data] {
    var values: [String: Data] = [:]
    let directory = ledger(task)
    let files = FileManager.default.enumerator(
      at: directory, includingPropertiesForKeys: [.isRegularFileKey])!
    for case let file as URL in files
    where file.pathExtension == "yaml" || file.pathExtension == "json" {
      values[file.path] = try Data(contentsOf: file)
    }
    return values
  }

  private func historyDatabase() throws {
    try execute(
      """
      CREATE TABLE threads(id PRIMARY KEY, cwd, name, updated_at, archived, source, attached_thread_parent_id, originator);
      CREATE TABLE thread_read_receipts(thread_id, first_unread_turn);
      """)
  }

  private func insertCodex(id: String, directory: String, timestamp: Int) throws {
    try execute(
      "INSERT INTO threads VALUES ('\(id)', '\(directory.replacingOccurrences(of: "'", with: "''"))', 'Same title', \(timestamp), 0, 'vscode', NULL, 'Codex Desktop')"
    )
  }

  private func execute(_ sql: String) throws {
    let file = home.appendingPathComponent(".codex/state_5.sqlite")
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    var database: OpaquePointer?
    guard sqlite3_open(file.path, &database) == SQLITE_OK else {
      throw CocoaError(.fileReadUnknown)
    }
    defer { sqlite3_close(database) }
    if sqlite3_exec(database, sql, nil, nil, nil) != SQLITE_OK {
      throw NSError(
        domain: "FixtureSQLite", code: 1,
        userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))])
    }
  }
}
