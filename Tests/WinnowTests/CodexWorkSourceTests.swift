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

  private func execute(_ url: URL, _ sql: String) throws {
    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    guard sqlite3_open(url.path, &database) == SQLITE_OK,
      sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK
    else { throw CocoaError(.fileWriteUnknown) }
  }
}
