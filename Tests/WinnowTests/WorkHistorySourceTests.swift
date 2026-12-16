import Foundation
import SQLite3
import XCTest

@testable import Winnow

final class WorkHistorySourceTests: XCTestCase {
  private var home: URL!

  override func setUpWithError() throws {
    home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

  func testCodexSearchFindsBeyondRecentLimitByTitleProjectAndNativeID() throws {
    let database = home.appendingPathComponent(".codex/state_5.sqlite")
    try execute(
      database,
      """
      CREATE TABLE threads(id PRIMARY KEY, cwd, name, updated_at, archived, source, attached_thread_parent_id, originator);
      CREATE TABLE thread_read_receipts(thread_id, first_unread_turn);
      """)
    let oldID = UUID().uuidString
    let recentID = UUID().uuidString
    for index in 0..<36 {
      let id = index == 0 ? oldID : (index == 35 ? recentID : UUID().uuidString)
      let title =
        index == 0
        ? String(repeating: "Long title ", count: 15) + "Needle"
        : (index == 35 ? String(repeating: "Long title ", count: 15) + "TailOnly" : "Recent")
      let directory = index == 0 ? "/alpha/shared" : "/beta/shared"
      try execute(
        database,
        "INSERT INTO threads VALUES (\(quote(id)), \(quote(directory)), \(quote(title)), \(index), 0, 'vscode', NULL, 'Codex Desktop')"
      )
    }
    XCTAssertEqual(try CodexWorkSource.load(home: home, includeReplies: false).count, 30)
    XCTAssertFalse(
      try CodexWorkSource.load(home: home, includeReplies: false).contains { $0.id == oldID })
    let recent = try CodexWorkSource.load(home: home, includeReplies: false)
    XCTAssertTrue(recent.first(where: { $0.id == recentID })?.title.hasSuffix("TailOnly") == true)
    XCTAssertEqual(try search(.codex, "s TailOnly").items.map(\.id), [recentID])
    for text in ["s Needle", "p /alpha/shared", "s \(oldID)"] {
      let result = try search(.codex, text)
      XCTAssertEqual(result.items.map(\.id), [oldID], text)
      XCTAssertEqual(result.items.first?.workspaces, ["/alpha/shared"])
      XCTAssertNil(result.items.first?.reply)
      XCTAssertTrue(result.coverage.contains("非归档"))
    }
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: home.appendingPathComponent(".codex/thread_history_1.sqlite").path))
    XCTAssertTrue(try search(.codex, "s ' OR 1=1 --").items.isEmpty)
  }

  func testOpenCodeHistorySearchUsesMetadataOutsideTheRecentThirty() throws {
    let database = home.appendingPathComponent(".local/share/opencode/opencode.db")
    try execute(
      database,
      """
      CREATE TABLE session_v2(id PRIMARY KEY, directory, title, time_updated, idle_outcome,
        time_idle, time_busy, time_viewed, parent_id, time_archived);
      """)
    for index in 0..<36 {
      try execute(
        database,
        "INSERT INTO session_v2 VALUES ('session-\(index)', '\(index == 0 ? "/alpha/shared" : "/beta/shared")', '\(index == 0 ? "Needle" : "Recent")', \(1000 + index), NULL, NULL, NULL, NULL, NULL, NULL)"
      )
    }
    XCTAssertEqual(try OpenCodeWorkSource.load(home: home, includeReplies: false).count, 30)
    // A deliberately unreadable message schema proves history does not inspect message bodies.
    try execute(database, "CREATE TABLE session_message(unrelated)")
    for text in ["s Needle", "p /alpha/shared", "s session-0"] {
      let result = try search(.openCode, text)
      XCTAssertEqual(result.items.map(\.id), ["session-0"], text)
      XCTAssertEqual(result.items.first?.workspaces, ["/alpha/shared"])
      XCTAssertNil(result.items.first?.reply)
    }
  }

  func testAntigravitySearchUsesAllWorkspaceMetadataAndDirectIDBypassesResultLimit() throws {
    let database = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    try execute(
      database,
      """
      CREATE TABLE conversation_summaries(conversation_id PRIMARY KEY, title, workspace_uris,
        last_modified_time, parent_conversation_id, nesting_depth);
      """)
    let date = ISO8601DateFormatter()
    for index in 0..<205 {
      let workspaces =
        index == 0 ? ["file:///alpha/shared", "file:///second/project"] : ["file:///beta/shared"]
      let json = String(decoding: try JSONEncoder().encode(workspaces), as: UTF8.self)
      let title = index == 0 ? "Common Needle" : "Common"
      try execute(
        database,
        "INSERT INTO conversation_summaries VALUES ('conversation-\(index)', \(quote(title)), \(quote(json)), \(quote(date.string(from: Date(timeIntervalSince1970: Double(index + 1))))), '', 0)"
      )
    }
    XCTAssertEqual(try AntigravityWorkSource.load(home: home, includeReplies: false).count, 30)
    for text in ["s Needle", "p /alpha/shared", "p /second/project", "s conversation-0"] {
      let result = try search(.antigravity, text)
      XCTAssertEqual(result.items.map(\.nativeID), ["conversation-0"], text)
      XCTAssertEqual(
        result.items.first?.workspaces, ["file:///alpha/shared", "file:///second/project"])
    }
    let broad = try search(.antigravity, "s Common")
    XCTAssertEqual(broad.items.count, 200)
    XCTAssertTrue(broad.coverage.contains("超过 200"))
    XCTAssertTrue(broad.warnings.contains { $0.contains("超过 200") })
    XCTAssertEqual(
      try search(.antigravity, "s conversation-0").items.first?.nativeID, "conversation-0")
  }

  func testBosunHistoryIncludesNonPendingPersonalTasksWithoutCrossProjectIdentityCollisions() throws
  {
    let data = home.appendingPathComponent("Library/Application Support/Bosun")
    let repositories = [
      home.appendingPathComponent("alpha/shared"), home.appendingPathComponent("beta/shared"),
    ]
    let projects: [[String: Any]] = try repositories.map { repository in
      try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
      let hash = repository.path.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
        ($0 ^ UInt64($1)) &* 1_099_511_628_211
      }
      let tasks = data.appendingPathComponent(
        "ledger/shared-\(String(format: "%016llx", hash))/.taskboard/tasks")
      try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
      for (id, owner, status) in [
        ("T-OLD", "me@example.test", "done"), ("T-FOREIGN", "other@example.test", "done"),
        ("T-DELETED", "me@example.test", "archived"),
      ] {
        try """
        schema_version: 1
        id: \(id)
        title: Needle
        status: \(status)
        workspace_key: workspace:test
        updated_at: '2026-12-01T00:00:00Z'
        assignee:
          email: \(owner)
        """.write(to: tasks.appendingPathComponent(id + ".yaml"), atomically: true, encoding: .utf8)
      }
      return [
        "name": "Shared", "path": repository.path, "repo_root": repository.path,
        "workspace_key": "workspace:test", "git_user": ["email": "me@example.test"],
      ]
    }
    try JSONSerialization.data(withJSONObject: ["schema_version": 2, "projects": projects])
      .write(to: data.appendingPathComponent("state.json"))
    XCTAssertTrue(try BosunWorkSource.load(home: home).isEmpty)
    for text in ["t Needle", "t T-OLD"] {
      let items = try search(.bosun, text).items
      XCTAssertEqual(items.count, 2)
      XCTAssertEqual(Set(items.map(\.key)).count, 2)
      XCTAssertTrue(
        items.allSatisfy {
          $0.nativeID == "T-OLD" && $0.status == .ended && $0.workspaceKey == "workspace:test"
        })
      XCTAssertEqual(Set(items.flatMap(\.workspaces)), Set(repositories.map(\.path)))
    }
    let items = try search(.bosun, "p \(repositories[0].path)").items
    XCTAssertEqual(items.count, 1)
    XCTAssertEqual(items.first?.workspaces, [repositories[0].path])
    XCTAssertTrue(try search(.bosun, "t T-FOREIGN").items.isEmpty)
    XCTAssertTrue(try search(.bosun, "t T-DELETED").items.isEmpty)
  }

  private func search(_ source: WorkSource, _ query: String) throws -> WorkHistoryResult {
    try WorkHistorySource.search(
      source, query: XCTUnwrap(WorkHistoryQuery(query, scope: .all)), home: home)
  }

  private func quote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
  }

  private func execute(_ url: URL, _ sql: String) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    guard sqlite3_open(url.path, &database) == SQLITE_OK,
      sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK
    else { throw CocoaError(.fileWriteUnknown) }
  }
}
