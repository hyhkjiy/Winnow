import Foundation
import SQLite3
import XCTest

@testable import Winnow

final class AntigravityWorkSourceTests: XCTestCase {
  private var home: URL!
  private var database: OpaquePointer?

  override func setUpWithError() throws {
    home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let database { sqlite3_close(database) }
    database = nil
    try FileManager.default.removeItem(at: home)
  }

  func testMissingDatabaseIsOptionalAndDoesNotCreateOne() throws {
    XCTAssertTrue(try AntigravityWorkSource.load(home: home, includeReplies: true).isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path))
  }

  func testMetadataDoesNotClaimCompletionOrExposePreview() throws {
    try createDatabase()
    try execute(
      """
      INSERT INTO conversation_summaries VALUES
      ('session', ' Example ', '["file:///tmp/My%20Project"]',
       '2026-12-14 02:00:00.123456+00:00', '', 0, 'CASCADE_RUN_STATUS_IDLE', 'private preview');
      """)
    for includeReplies in [false, true] {
      let items = try AntigravityWorkSource.load(home: home, includeReplies: includeReplies)
      let item = try XCTUnwrap(items.first)
      XCTAssertEqual(items.count, 1)
      XCTAssertEqual(item.id, "session")
      XCTAssertEqual(item.project, "My Project")
      XCTAssertEqual(item.title, "Example")
      XCTAssertEqual(item.status, .unknown)
      XCTAssertNil(item.reply)
      XCTAssertNil(item.url)
      XCTAssertEqual(item.updated.timeIntervalSince1970, 1_797_213_600.123, accuracy: 0.01)
    }
  }

  func testLimitsRecentTopLevelSessionsAndExcludesParentMapping() throws {
    try createDatabase()
    try execute("CREATE TABLE conversation_parents (conversation_id TEXT, parent_id TEXT);")
    for index in 0..<35 {
      try execute(
        """
        INSERT INTO conversation_summaries VALUES
        ('s\(index)', 'Title', '[]', '2026-12-14 02:00:\(String(format: "%02d", index))+00:00',
         '', 0, '', '');
        """)
    }
    try execute(
      """
      UPDATE conversation_summaries SET parent_conversation_id = 'parent' WHERE conversation_id = 's34';
      UPDATE conversation_summaries SET nesting_depth = 1 WHERE conversation_id = 's33';
      INSERT INTO conversation_parents VALUES ('s32', 'parent');
      """)
    let items = try AntigravityWorkSource.load(home: home, includeReplies: false)
    XCTAssertEqual(items.count, 30)
    XCTAssertEqual(items.first?.id, "s31")
    XCTAssertEqual(items.last?.id, "s2")
  }

  func testSkipsInvalidIdentityAndDateAndUsesMetadataFallbacks() throws {
    try createDatabase()
    try execute(
      """
      INSERT INTO conversation_summaries VALUES
      ('', 'Title', '[]', '2026-12-14 02:00:00+00:00', '', 0, '', ''),
      ('invalid-date', 'Title', '[]', 'invalid', '', 0, '', ''),
      ('valid', '  ', 'not-json', '2026-12-14 02:00:00+00:00', '', 0, '', '');
      """)
    let items = try AntigravityWorkSource.load(home: home, includeReplies: false)
    XCTAssertEqual(items.map(\.id), ["valid"])
    XCTAssertEqual(items.first?.project, "Antigravity")
    XCTAssertEqual(items.first?.title, "Antigravity 会话")
  }

  func testIncompatibleSchemaThrowsInsteadOfAppearingEmpty() throws {
    try createDatabase()
    try execute("DROP TABLE conversation_summaries;")
    XCTAssertThrowsError(try AntigravityWorkSource.load(home: home, includeReplies: false))
  }

  private var databaseURL: URL {
    home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
  }

  private func createDatabase() throws {
    try FileManager.default.createDirectory(
      at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    XCTAssertEqual(sqlite3_open(databaseURL.path, &database), SQLITE_OK)
    try execute(
      """
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY, title TEXT, workspace_uris TEXT,
        last_modified_time TEXT, parent_conversation_id TEXT, nesting_depth INTEGER,
        status TEXT, preview TEXT);
      """)
  }

  private func execute(_ sql: String) throws {
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
      throw NSError(domain: "AntigravityFixture", code: 1)
    }
  }
}
