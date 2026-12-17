import Foundation
import SQLite3
import XCTest

@testable import Winnow

final class CodexWorkSourceTests: XCTestCase {
  func testOnlyDesktopRootsAndCurrentCompletedReply() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = home.appendingPathComponent(".codex")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let id = UUID().uuidString
    let old = UUID().uuidString
    let state = directory.appendingPathComponent("state_5.sqlite")
    let history = directory.appendingPathComponent("thread_history_1.sqlite")
    try execute(
      state,
      """
      CREATE TABLE threads(id, cwd, name, updated_at, archived, source, attached_thread_parent_id, originator);
      CREATE TABLE thread_read_receipts(thread_id, first_unread_turn);
      INSERT INTO threads VALUES
        ('\(id)', '/repo/demo', 'Test', unixepoch(), 0, 'vscode', NULL, 'Codex Desktop'),
        ('\(old)', '/repo/old', 'Old', 1000, 0, 'vscode', NULL, 'Codex Desktop'),
        ('\(UUID().uuidString)', '/a', 'Hidden', 50, 1, 'vscode', NULL, 'Codex Desktop'),
        ('\(UUID().uuidString)', '/b', 'Child', 70, 0, 'vscode', 'p', 'Codex Desktop');
      INSERT INTO thread_read_receipts VALUES ('\(id)', 'turn');
      """)
    try execute(
      history,
      """
      CREATE TABLE thread_turns(thread_id, status, turn_id, final_agent_item_id, completed_at, rollout_ordinal);
      CREATE TABLE thread_items(thread_id, turn_id, item_id, item_type, item_json);
      INSERT INTO thread_turns VALUES ('\(id)', 'completed', 'turn', 'm', unixepoch(), 1),
        ('\(old)', 'inProgress', 'stale', NULL, NULL, 1);
      INSERT INTO thread_items VALUES ('\(id)', 'turn', 'm', 'agentMessage', '{"text":"请选择"}');
      """)
    var items = try CodexWorkSource.load(home: home, includeReplies: false)
    XCTAssertEqual(items.map(\.status), [.unread, .unknown])
    XCTAssertEqual(items.first?.url?.absoluteString, "codex://threads/\(id)")
    XCTAssertNil(items.first?.reply)
    let requestKey = try XCTUnwrap(items.first?.requestKey)
    let stateBefore = try Data(contentsOf: state)
    let historyBefore = try Data(contentsOf: history)
    items = try CodexWorkSource.load(home: home, includeReplies: true)
    XCTAssertEqual(items.first?.reply, "请选择")
    XCTAssertEqual(items.first?.requestKey, requestKey)
    XCTAssertEqual(try Data(contentsOf: state), stateBefore)
    XCTAssertEqual(try Data(contentsOf: history), historyBefore)
    try execute(
      state, "UPDATE threads SET name = 'Renamed', updated_at = updated_at + 1 WHERE id = '\(id)'")
    XCTAssertEqual(
      try CodexWorkSource.load(home: home, includeReplies: false).first?.requestKey, requestKey)
    try execute(
      history, "INSERT INTO thread_turns VALUES ('\(id)', 'inProgress', 'new', NULL, NULL, 2)")
    items = try CodexWorkSource.load(home: home, includeReplies: true)
    XCTAssertEqual(items.first?.status, .running)
    XCTAssertNotEqual(items.first?.requestKey, requestKey)
    XCTAssertNil(items.first?.reply)
  }

  func testFailedErrorMessageBranchProjectRootsAndStaleInProgress() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = home.appendingPathComponent(".codex")
    let repoDir = home.appendingPathComponent("repo/bem")
    let worktreeDir = home.appendingPathComponent(".codex/worktrees/bem-wt/bem")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: worktreeDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }

    let failedID = UUID().uuidString
    let staleRunID = UUID().uuidString
    let state = directory.appendingPathComponent("state_5.sqlite")
    let history = directory.appendingPathComponent("thread_history_1.sqlite")
    let nowSec = Int(Date().timeIntervalSince1970)
    try execute(
      state,
      """
      CREATE TABLE projects(id TEXT PRIMARY KEY, name TEXT NOT NULL);
      CREATE TABLE project_roots(project_id TEXT NOT NULL, position INTEGER NOT NULL, path TEXT NOT NULL);
      CREATE TABLE threads(id, cwd, name, updated_at, archived, source, attached_thread_parent_id, originator, git_branch, git_origin_url);
      CREATE TABLE thread_read_receipts(thread_id, first_unread_turn);
      INSERT INTO projects VALUES ('p1', 'Bem Main');
      INSERT INTO project_roots VALUES ('p1', 0, '\(repoDir.path)');
      INSERT INTO threads VALUES
        ('\(failedID)', '\(worktreeDir.path)', 'Failed Thread', \(nowSec - 10), 0, 'vscode', NULL, 'Codex Desktop', 'feat/branch-1', 'git@example.com:team/bem.git'),
        ('\(staleRunID)', '\(repoDir.path)', 'Stale Running', \(nowSec - 1200), 0, 'vscode', NULL, 'Codex Desktop', 'main', NULL);
      INSERT INTO thread_read_receipts VALUES ('\(failedID)', 't1');
      """)
    try execute(
      history,
      """
      CREATE TABLE thread_turns(thread_id, status, turn_id, final_agent_item_id, completed_at, rollout_ordinal, error_json);
      CREATE TABLE thread_items(thread_id, turn_id, item_id, item_type, item_json);
      INSERT INTO thread_turns VALUES
        ('\(failedID)', 'failed', 't1', NULL, NULL, 1, '{"message":"需要确认权限"}'),
        ('\(staleRunID)', 'inProgress', 't2', NULL, NULL, 1, NULL);
      """)

    let items = try CodexWorkSource.load(home: home, includeReplies: false)
    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    XCTAssertEqual(byID[failedID]?.status, .blocked)
    XCTAssertEqual(byID[failedID]?.statusReason, "需要确认权限")
    XCTAssertEqual(byID[failedID]?.gitBranch, "feat/branch-1")
    XCTAssertEqual(byID[failedID]?.project, "bem")
    XCTAssertEqual(byID[staleRunID]?.status, .unknown)
    XCTAssertEqual(byID[staleRunID]?.project, "Bem Main")
  }

  private func execute(_ url: URL, _ sql: String) throws {
    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    guard sqlite3_open(url.path, &database) == SQLITE_OK,
      sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK
    else { throw CocoaError(.fileWriteUnknown) }
  }
}
