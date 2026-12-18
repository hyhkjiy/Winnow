import Foundation
import SQLite3
import XCTest

@testable import Winnow

final class OpenCodeWorkSourceTests: XCTestCase {
  private var home: URL!
  private var database: OpaquePointer?

  override func setUpWithError() throws {
    home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = home.appendingPathComponent(".local/share/opencode")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    XCTAssertEqual(
      sqlite3_open(directory.appendingPathComponent("opencode.db").path, &database), SQLITE_OK)
    try execute(
      """
      CREATE TABLE session_v2 (id TEXT PRIMARY KEY, directory TEXT, title TEXT,
        time_updated INTEGER, parent_id TEXT, time_archived INTEGER,
        idle_outcome TEXT, time_idle INTEGER, time_busy INTEGER, time_viewed INTEGER);
      CREATE TABLE session_message (id TEXT PRIMARY KEY, session_id TEXT, type TEXT,
        seq INTEGER, time_created INTEGER, data TEXT);
      CREATE UNIQUE INDEX session_message_session_seq_idx ON session_message(session_id, seq);
      CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INTEGER,
        type TEXT, data TEXT, PRIMARY KEY(message_id, ordinal));
      """)
  }

  override func tearDownWithError() throws {
    sqlite3_close(database)
    try FileManager.default.removeItem(at: home)
  }

  func testMissingInstallationIsEmpty() throws {
    XCTAssertTrue(
      try OpenCodeWorkSource.load(
        home: home.appendingPathComponent("missing"), includeReplies: true
      ).isEmpty)
  }

  func testLimitsAndFiltersSessionsAndConvertsMilliseconds() throws {
    for index in 1...35 {
      try session("s\(index)", updated: index * 1000)
    }
    try session("child", updated: 99000, parent: "parent")
    try session("archived", updated: 99000, archived: true)
    let items = try OpenCodeWorkSource.load(home: home, includeReplies: false)
    XCTAssertEqual(items.count, 30)
    XCTAssertEqual(items.first?.id, "s35")
    XCTAssertEqual(items.last?.id, "s6")
    XCTAssertEqual(items.first?.updated, Date(timeIntervalSince1970: 35))
    XCTAssertEqual(items.first?.project, "project")
    XCTAssertTrue(items.allSatisfy { $0.status == .unknown && $0.reply == nil && $0.url == nil })
  }

  func testReplyIsOptInBoundedAndUsesFinalTextPart() throws {
    try session("s")
    try message("m", role: "assistant", completed: true, finish: "stop")
    try part(1, message: "m", text: "earlier")
    let text = String(repeating: "界", count: 1600) + "end"
    try part(2, message: "m", text: text)
    try part(3, message: "m", text: "synthetic", synthetic: true)
    let hidden = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: false).first)
    XCTAssertNil(hidden.reply)
    let requestKey = try XCTUnwrap(hidden.requestKey)
    let visible = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(visible.status, .ended)
    XCTAssertEqual(visible.reply, String(text.suffix(1500)))
    XCTAssertEqual(visible.requestKey, requestKey)
    try execute(
      "UPDATE session_v2 SET title = 'Renamed', time_updated = time_updated + 1 WHERE id = 's'")
    XCTAssertEqual(
      try OpenCodeWorkSource.load(home: home, includeReplies: false).first?.requestKey, requestKey)
    XCTAssertNil(visible.url)
  }

  func testIncompleteToolErrorAndNewUserRemainUnknownWithoutReplies() throws {
    try session("s")
    try message("m1", role: "assistant", completed: true, finish: "stop")
    try part(1, message: "m1", text: "old reply")
    for (index, specification) in [
      ("assistant", false, "stop", false),
      ("assistant", true, "tool-calls", false),
      ("assistant", true, "unknown", false),
      ("assistant", true, "stop", true),
      ("user", true, "stop", false),
    ].enumerated() {
      try message(
        "m\(index + 2)", role: specification.0, completed: specification.1,
        finish: specification.2, error: specification.3, created: index + 2)
      let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
      XCTAssertEqual(item.status, .unknown)
      XCTAssertNil(item.reply)
    }
  }

  func testRepliesDisabledDoesNotQueryParts() throws {
    try session("s")
    try message("m", role: "assistant", completed: true, finish: "stop")
    try execute("DROP TABLE session_part")
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: false).first)
    XCTAssertEqual(item.status, .ended)
    XCTAssertNil(item.reply)
  }

  func testMalformedMetadataIsUnknown() throws {
    try session("s")
    try execute("INSERT INTO session_message VALUES ('m', 's', 'assistant', 1, 1, 'invalid json')")
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(item.status, .unknown)
    XCTAssertNil(item.reply)
  }

  func testV2IsUsedEvenWhenLegacySessionsExist() throws {
    try execute("CREATE TABLE session (id TEXT, time_updated INTEGER)")
    try execute("INSERT INTO session VALUES ('legacy', 999999999)")
    try session("v2")
    XCTAssertEqual(try OpenCodeWorkSource.load(home: home, includeReplies: true).map(\.id), ["v2"])
  }

  func testMissingV2DoesNotFallBackToLegacySessions() throws {
    try execute("DROP TABLE session_v2")
    try execute("CREATE TABLE session (id TEXT)")
    try execute("INSERT INTO session VALUES ('legacy')")
    XCTAssertTrue(try OpenCodeWorkSource.load(home: home, includeReplies: true).isEmpty)
  }

  func testMissingMessagesPreservesV2Sessions() throws {
    try session("s")
    try execute("DROP TABLE session_message")
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(item.id, "s")
    XCTAssertEqual(item.status, .unknown)
    XCTAssertNil(item.reply)
  }

  func testMissingPartsUsesBoundedInlineContent() throws {
    try session("s")
    let text = String(repeating: "界", count: 1600) + "end"
    try message(
      "m", role: "assistant", completed: true, finish: "stop",
      content: [
        ["type": "text", "text": "earlier"],
        ["type": "reasoning", "text": "private reasoning"],
        ["type": "text", "text": text],
        ["type": "text", "text": "ignored", "ignored": true],
      ])
    try execute("DROP TABLE session_part")
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(item.status, .ended)
    XCTAssertEqual(item.reply, String(text.suffix(1500)))
  }

  func testEmptyPartsUsesInlineContentWithoutSharedTables() throws {
    try session("s")
    try message(
      "m", role: "assistant", completed: true, finish: "stop",
      content: [["type": "text", "text": "inline reply"]])
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(item.reply, "inline reply")
    XCTAssertNil(item.url)
  }

  func testNullTitlePreservesV2Session() throws {
    try session("s")
    try execute("UPDATE session_v2 SET title = NULL")
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: false).first)
    XCTAssertEqual(item.title, "OpenCode")
  }

  func testLatestEventDoesNotReuseEarlierReply() throws {
    try session("s")
    try message(
      "m1", role: "assistant", completed: true, finish: "stop",
      content: [["type": "text", "text": "earlier reply"]])
    try message("m2", role: "idle", completed: false, finish: "", created: 2)
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(item.status, .unknown)
    XCTAssertNil(item.reply)
  }

  func testSucceededIdleIsEndedAndFindsCompletedAssistantReply() throws {
    try session("s")
    try message(
      "m", role: "assistant", completed: true, finish: "stop",
      content: [["type": "text", "text": "final reply"]])
    let time = Int(Date().timeIntervalSince1970 * 1000) - 1000
    try idle(time: time, viewed: time + 1)
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(item.status, .ended)
    XCTAssertEqual(item.reply, "final reply")
  }

  func testRecentSucceededIdleAfterViewedIsUnread() throws {
    try session("s")
    try message(
      "m", role: "assistant", completed: true, finish: "stop",
      content: [["type": "text", "text": "unread reply"]])
    let time = Int(Date().timeIntervalSince1970 * 1000) - 1000
    try idle(time: time, viewed: time - 1)
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(item.status, .unread)
    XCTAssertEqual(item.reply, "unread reply")
  }

  func testOldIdleOrMissingViewTimeDoesNotClaimUnread() throws {
    try session("s")
    let time = Int(Date().timeIntervalSince1970 * 1000) - 172_800_000
    try idle(time: time, viewed: time - 1)
    XCTAssertEqual(
      try OpenCodeWorkSource.load(home: home, includeReplies: false).first?.status, .ended)
    try execute("UPDATE session_v2 SET time_viewed = NULL")
    XCTAssertEqual(
      try OpenCodeWorkSource.load(home: home, includeReplies: false).first?.status, .ended)
  }

  func testNewBusyOrMismatchedIdleCannotReuseIdleState() throws {
    try session("s")
    let time = Int(Date().timeIntervalSince1970 * 1000) - 1000
    try idle(time: time, viewed: time - 1)
    try execute("UPDATE session_v2 SET time_busy = \(time + 1)")
    let running = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(running.status, .running)
    XCTAssertNil(running.reply)
    try execute("UPDATE session_v2 SET time_busy = 1, time_idle = \(time - 1)")
    XCTAssertEqual(
      try OpenCodeWorkSource.load(home: home, includeReplies: true).first?.status, .unknown)
  }

  func testSessionURLAndProjectWorktreeAndClaimedRunningState() throws {
    XCTAssertEqual(
      OpenCodeWorkSource.sessionURL(for: "ses_d9c1ac144")?.absoluteString,
      "opencode://session/ses_d9c1ac144")
    XCTAssertNil(OpenCodeWorkSource.sessionURL(for: "s"))
    XCTAssertNil(OpenCodeWorkSource.sessionURL(for: "ses_bad/path"))
    XCTAssertNil(OpenCodeWorkSource.sessionURL(for: "ses..bad"))

    try execute(
      """
      CREATE TABLE project (id TEXT PRIMARY KEY, worktree TEXT NOT NULL, name TEXT);
      ALTER TABLE session_v2 ADD COLUMN project_id TEXT;
      ALTER TABLE session_v2 ADD COLUMN time_suspended INTEGER;
      INSERT INTO project VALUES ('p1', '/repo/bahoudu', 'bahoudu');
      """)
    let nowMs = Int(Date().timeIntervalSince1970 * 1000)
    try execute(
      """
      INSERT INTO session_v2 (id, project_id, directory, title, time_updated, time_busy, time_idle, time_suspended)
      VALUES
        ('ses_active123', 'p1', '/Users/test/.local/share/opencode/worktree/abc/tidy-lagoon', 'Worktree Run', \(nowMs), \(nowMs - 5000), \(nowMs - 20000), NULL),
        ('ses_claimed1', 'p1', '/repo/bahoudu', 'Claimed Lease', \(nowMs - 1000), \(nowMs - 5000), \(nowMs - 20000), \(nowMs - 5000)),
        ('ses_stale12345', 'p1', '/repo/bahoudu', 'Stale Busy', \(nowMs - 4_000_000), \(nowMs - 4_000_000), NULL, \(nowMs - 4_000_000));
      """)
    let items = try OpenCodeWorkSource.load(home: home, includeReplies: false)
    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    XCTAssertEqual(byID["ses_active123"]?.status, .running)
    XCTAssertEqual(byID["ses_active123"]?.project, "bahoudu")
    XCTAssertEqual(
      byID["ses_active123"]?.url?.absoluteString, "opencode://session/ses_active123")
    XCTAssertEqual(
      byID["ses_active123"]?.workspaces,
      ["/Users/test/.local/share/opencode/worktree/abc/tidy-lagoon", "/repo/bahoudu"])
    XCTAssertEqual(byID["ses_claimed1"]?.status, .running)
    XCTAssertEqual(byID["ses_stale12345"]?.status, .unknown)
  }

  func testFailedAndInterruptedIdleDoNotExposeOldReply() throws {
    try session("s")
    try message(
      "m", role: "assistant", completed: true, finish: "stop",
      content: [["type": "text", "text": "old reply"]])
    let time = Int(Date().timeIntervalSince1970 * 1000) - 1000
    try idle(time: time, viewed: time - 1, outcome: "failed")
    let failed = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(failed.status, .blocked)
    XCTAssertNil(failed.reply)
    try execute("DELETE FROM session_message WHERE type = 'idle'")
    try idle(time: time, viewed: time - 1, outcome: "interrupted")
    let interrupted = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(interrupted.status, .ended)
    XCTAssertNil(interrupted.reply)
  }

  func testNewUserAfterIdlePreventsReusingEndedState() throws {
    try session("s")
    let time = Int(Date().timeIntervalSince1970 * 1000) - 1000
    try idle(time: time, viewed: time - 1)
    try message("new", role: "user", completed: false, finish: "", created: 3)
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(item.status, .unknown)
    XCTAssertNil(item.reply)
  }

  func testMissingMessageTableStillUsesAuthoritativeIdleFields() throws {
    try session("s")
    let time = Int(Date().timeIntervalSince1970 * 1000) - 1000
    try idle(time: time, viewed: time + 1)
    try execute("DROP TABLE session_message")
    let item = try XCTUnwrap(OpenCodeWorkSource.load(home: home, includeReplies: true).first)
    XCTAssertEqual(item.status, .ended)
    XCTAssertNil(item.reply)
  }

  private func idle(time: Int, viewed: Int, outcome: String = "succeeded") throws {
    try execute(
      """
      UPDATE session_v2 SET idle_outcome = '\(outcome)', time_idle = \(time),
        time_busy = 500, time_viewed = \(viewed), time_updated = \(time) WHERE id = 's'
      """)
    let data: [String: Any] = ["outcome": outcome, "time": ["created": time]]
    try execute(
      "INSERT INTO session_message VALUES ('idle', 's', 'idle', 2, \(time), \(try literal(data)))")
  }

  private func session(
    _ id: String, updated: Int = 1000, parent: String? = nil,
    archived: Bool = false
  ) throws {
    try execute(
      """
      INSERT INTO session_v2 (id, directory, title, time_updated, parent_id, time_archived)
      VALUES ('\(id)', '/tmp/project', 'Fixture', \(updated),
        \(parent.map { "'\($0)'" } ?? "NULL"), \(archived ? "1" : "NULL"))
      """)
  }

  private func message(
    _ id: String, role: String, completed: Bool, finish: String,
    error: Bool = false, created: Int = 1, content: [[String: Any]] = []
  ) throws {
    var data: [String: Any] = [
      "finish": finish, "content": content,
      "time": completed ? ["completed": 1000] : [:],
    ]
    if error { data["error"] = ["name": "FixtureError"] }
    try execute(
      "INSERT INTO session_message VALUES ('\(id)', 's', '\(role)', \(created), 1, \(try literal(data)))"
    )
  }

  private func part(_ ordinal: Int, message: String, text: String, synthetic: Bool = false) throws {
    let data: [String: Any] = ["type": "text", "text": text, "synthetic": synthetic]
    try execute(
      "INSERT INTO session_part VALUES ('\(message)', 's', \(ordinal), 'text', \(try literal(data)))"
    )
  }

  private func literal(_ value: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: value)
    return "'" + String(decoding: data, as: UTF8.self).replacingOccurrences(of: "'", with: "''")
      + "'"
  }

  private func execute(_ sql: String) throws {
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
      throw NSError(domain: "OpenCodeFixture", code: Int(sqlite3_errcode(database)))
    }
  }
}
