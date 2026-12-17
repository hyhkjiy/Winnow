import Foundation
import SQLite3
import XCTest

@testable import Winnow

final class WorkDetailLoaderTests: XCTestCase {
  private var home: URL!

  override func setUpWithError() throws {
    home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: home)
  }

  func testLoadsCodexReplyAndErrorMessage() throws {
    let dir = home.appendingPathComponent(".codex")
    let history = dir.appendingPathComponent("thread_history_1.sqlite")
    let id = UUID().uuidString
    try execute(
      history,
      """
      CREATE TABLE thread_turns(thread_id, status, turn_id, final_agent_item_id, rollout_ordinal, error_json);
      CREATE TABLE thread_items(thread_id, turn_id, item_id, item_type, item_json, rollout_ordinal);
      INSERT INTO thread_turns VALUES ('\(id)', 'failed', 't1', 'm1', 1, '{"message":"工具调用被拒绝"}');
      INSERT INTO thread_items VALUES ('\(id)', 't1', 'm1', 'agentMessage', '{"text":"请确认是否允许写入配置"}', 1);
      """)
    let item = WorkItem(
      source: .codex, id: id, project: "demo", title: "Test", status: .blocked, updated: Date())
    let snapshot = WorkDetailLoader.load(for: item, home: home)
    XCTAssertEqual(snapshot.errorMessage, "工具调用被拒绝")
    XCTAssertEqual(snapshot.excerpt, "请确认是否允许写入配置")
  }

  func testLoadsOpenCodePartAndError() throws {
    let db = home.appendingPathComponent(".local/share/opencode/opencode.db")
    try execute(
      db,
      """
      CREATE TABLE session_message (id TEXT PRIMARY KEY, session_id TEXT, type TEXT, seq INTEGER, data TEXT);
      CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INTEGER, type TEXT, data TEXT);
      INSERT INTO session_message VALUES ('m1', 'ses_1', 'assistant', 1, '{"error":{"data":{"message":"Model rate limited"}}}');
      INSERT INTO session_part VALUES ('m1', 'ses_1', 1, 'text', '{"type":"text","text":"尝试重试中"}');
      """)
    let item = WorkItem(
      source: .openCode, id: "ses_1", project: "demo", title: "OC", status: .blocked, updated: Date())
    let snapshot = WorkDetailLoader.load(for: item, home: home)
    XCTAssertEqual(snapshot.errorMessage, "Model rate limited")
    XCTAssertEqual(snapshot.excerpt, "尝试重试中")
  }

  func testLoadsAntigravityTailTranscriptAndFallsBackToPreview() throws {
    let convID = "conv-tail"
    let logDir = home.appendingPathComponent(".gemini/antigravity/brain/\(convID)/.system_generated/logs")
    try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
    let logFile = logDir.appendingPathComponent("transcript.jsonl")
    let padding = String(repeating: "x", count: 800)
    var lines = (0..<120).map {
      "{\"type\":\"GENERIC\",\"status\":\"DONE\",\"content\":\"\(padding)-\($0)\"}"
    }
    lines.append("{\"type\":\"PLANNER_RESPONSE\",\"status\":\"DONE\",\"content\":\"最后回复：请选择方案 A 或 B\"}")
    lines.append("{\"type\":\"ERROR_MESSAGE\",\"status\":\"ERROR\",\"error\":{\"message\":\"沙箱命令超时\"}}")
    try lines.joined(separator: "\n").write(to: logFile, atomically: true, encoding: .utf8)

    let item = WorkItem(
      source: .antigravity, id: convID, project: "winnow", title: "AG", status: .ended,
      updated: Date())
    let snapshot = WorkDetailLoader.load(for: item, home: home)
    XCTAssertEqual(snapshot.excerpt, "最后回复：请选择方案 A 或 B")
    XCTAssertEqual(snapshot.excerptLabel, "最近回复")
    XCTAssertEqual(snapshot.errorMessage, "沙箱命令超时")

    let previewDB = home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    try execute(
      previewDB,
      """
      CREATE TABLE conversation_summaries(conversation_id TEXT PRIMARY KEY, preview TEXT);
      INSERT INTO conversation_summaries VALUES ('conv-preview', '摘要兜底内容');
      """)
    let fallbackItem = WorkItem(
      source: .antigravity, id: "conv-preview", project: "winnow", title: "AG2", status: .ended,
      updated: Date())
    let fallback = WorkDetailLoader.load(for: fallbackItem, home: home)
    XCTAssertEqual(fallback.excerpt, "摘要兜底内容")
    XCTAssertEqual(fallback.excerptLabel, "会话预览")
  }

  func testLoadsBosunStatusReason() {
    let item = WorkItem(
      source: .bosun, id: "bosun:repo:T-1", project: "winnow", title: "Task", status: .blocked,
      updated: Date(), statusReason: "等待人工审批")
    let snapshot = WorkDetailLoader.load(for: item, home: home)
    XCTAssertEqual(snapshot.errorMessage, "等待人工审批")
    XCTAssertNil(snapshot.excerpt)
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
