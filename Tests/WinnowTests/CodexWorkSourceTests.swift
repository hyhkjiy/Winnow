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

  func testIncludesInteractiveCLISessionsAndExcludesExecAndT3Code() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = home.appendingPathComponent(".codex")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }

    let desktopID = UUID().uuidString
    let cliID = UUID().uuidString
    let execID = UUID().uuidString
    let t3ID = UUID().uuidString
    let childID = UUID().uuidString
    let state = directory.appendingPathComponent("state_5.sqlite")
    let nowSec = Int(Date().timeIntervalSince1970)
    try execute(
      state,
      """
      CREATE TABLE threads(id, cwd, name, title, updated_at, archived, source, attached_thread_parent_id, originator);
      CREATE TABLE thread_read_receipts(thread_id, first_unread_turn);
      INSERT INTO threads VALUES
        ('\(desktopID)', '/repo/a', 'Desktop Task', 'Desktop Title', \(nowSec), 0, 'vscode', NULL, 'Codex Desktop'),
        ('\(cliID)', '/repo/b', '', 'CLI Fallback Title', \(nowSec - 1), 0, 'cli', NULL, 'codex_cli_rs'),
        ('\(execID)', '/repo/c', 'Headless Exec', 'Headless Exec', \(nowSec - 2), 0, 'exec', NULL, NULL),
        ('\(t3ID)', '/repo/d', 'T3 Thread', 'T3 Thread', \(nowSec - 3), 0, 'vscode', NULL, 'T3 Code'),
        ('\(childID)', '/repo/e', 'Subagent', 'Subagent', \(nowSec - 4), 0, 'cli', '\(cliID)', 'codex_cli_rs');
      """)

    let items = try CodexWorkSource.load(home: home, includeReplies: false)
    XCTAssertEqual(items.map(\.id), [desktopID, cliID])

    let desktop = try XCTUnwrap(items.first { $0.id == desktopID })
    XCTAssertEqual(desktop.url?.absoluteString, "codex://threads/\(desktopID)")
    XCTAssertFalse(desktop.isCLI)

    let cli = try XCTUnwrap(items.first { $0.id == cliID })
    XCTAssertNil(cli.url)
    XCTAssertTrue(cli.isCLI)
    XCTAssertEqual(cli.title, "CLI Fallback Title")
    XCTAssertEqual(cli.resumeCommand, "codex resume \(cliID)")
  }

  func testReadsCleanlyCheckpointedWALDatabaseWithoutSHM() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = home.appendingPathComponent(".codex")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600],
        ofItemAtPath: directory.appendingPathComponent("state_5.sqlite").path)
      try? FileManager.default.removeItem(at: home)
    }

    let id = UUID().uuidString
    let stateURL = directory.appendingPathComponent("state_5.sqlite")
    let historyURL = directory.appendingPathComponent("thread_history_1.sqlite")
    let nowSec = Int(Date().timeIntervalSince1970)

    try execute(
      stateURL,
      """
      PRAGMA journal_mode = WAL;
      CREATE TABLE threads(id, cwd, name, updated_at, archived, source, attached_thread_parent_id, originator);
      CREATE TABLE thread_read_receipts(thread_id, first_unread_turn);
      INSERT INTO threads VALUES
        ('\(id)', '/repo/demo', 'Checkpointed WAL', \(nowSec), 0, 'vscode', NULL, 'Codex Desktop');
      INSERT INTO thread_read_receipts VALUES ('\(id)', 't1');
      PRAGMA wal_checkpoint(TRUNCATE);
      """)
    try execute(
      historyURL,
      """
      PRAGMA journal_mode = WAL;
      CREATE TABLE thread_turns(thread_id, status, turn_id, final_agent_item_id, completed_at, rollout_ordinal);
      CREATE TABLE thread_items(thread_id, turn_id, item_id, item_type, item_json);
      INSERT INTO thread_turns VALUES ('\(id)', 'completed', 't1', 'm1', \(nowSec), 1);
      INSERT INTO thread_items VALUES ('\(id)', 't1', 'm1', 'agentMessage', '{"text":"已完成检查"}');
      PRAGMA wal_checkpoint(TRUNCATE);
      """)

    // Remove sidecars to mirror idle Codex on disk
    for base in [stateURL, historyURL] {
      for suffix in ["-wal", "-shm"] {
        let sidecar = URL(fileURLWithPath: base.path + suffix)
        if FileManager.default.fileExists(atPath: sidecar.path) {
          try FileManager.default.removeItem(at: sidecar)
        }
      }
    }

    // Also make directory read-only so SQLite cannot create -shm during readonly_shm=1 open
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)

    let items = try CodexWorkSource.load(home: home, includeReplies: true)
    XCTAssertEqual(items.map(\.id), [id])
    XCTAssertEqual(items.first?.status, .unread)
    XCTAssertEqual(items.first?.reply, "已完成检查")
    XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path + "-shm"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path + "-wal"))

    // openImmutableIfCheckpointed returns nil when -wal exists
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    try Data("wal".utf8).write(to: URL(fileURLWithPath: stateURL.path + "-wal"))
    XCTAssertNil(try WorkDatabase.openImmutableIfCheckpointed(at: stateURL))
    try FileManager.default.removeItem(atPath: stateURL.path + "-wal")

    // Throws .inaccessible when DB itself is unreadable
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: stateURL.path)
    XCTAssertThrowsError(try WorkDatabase.openImmutableIfCheckpointed(at: stateURL)) { error in
      XCTAssertEqual((error as? WorkDatabase.Failure)?.kind, .inaccessible)
    }
  }

  private func execute(_ url: URL, _ sql: String) throws {
    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    guard sqlite3_open(url.path, &database) == SQLITE_OK,
      sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK
    else { throw CocoaError(.fileWriteUnknown) }
  }
}
