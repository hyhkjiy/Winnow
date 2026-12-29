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
    try? FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: databaseURL.deletingLastPathComponent().path)
    try FileManager.default.removeItem(at: home)
  }

  func testMissingDatabaseIsOptionalAndDoesNotCreateOne() throws {
    XCTAssertTrue(try AntigravityWorkSource.load(home: home, includeReplies: true).isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path))
  }

  func testMetadataMapsIdleStatusAndDoesNotExposePreview() throws {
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
      XCTAssertEqual(item.status, .ended)
      XCTAssertFalse(item.hasUnreadResult)
      XCTAssertNil(item.reply)
      XCTAssertNil(item.url)
      XCTAssertEqual(item.updated.timeIntervalSince1970, 1_797_213_600.123, accuracy: 0.01)
    }
  }

  func testCLISessionsUseResumeCommandPreviewFallbackAndFilterBosunNoise() throws {
    try createDatabase()
    try execute("ALTER TABLE conversation_summaries ADD COLUMN source TEXT DEFAULT '';")
    let timestamp = "2026-12-14 02:00:00+00:00"
    try execute(
      """
      INSERT INTO conversation_summaries VALUES
      ('cli-real', '  ', '["file:///Users/alice/work/demo"]', '\(timestamp)', '', 0,
       'CASCADE_RUN_STATUS_IDLE', '  Fix   auth\nbug  ', 'CORTEX_TRAJECTORY_SOURCE_CLI'),
      ('cli-punct', '', '["file:///Users/alice/work/bosun"]', '\(timestamp)', '', 0,
       'CASCADE_RUN_STATUS_IDLE', '---', 'CORTEX_TRAJECTORY_SOURCE_CLI'),
      ('desktop-empty', '', '["file:///Users/alice/work/demo"]', '\(timestamp)', '', 0,
       'CASCADE_RUN_STATUS_IDLE', 'Private desktop preview', ''),
      ('noise-harness', '', '["file:///Users/alice/Library/Application%20Support/Bosun/chat/harness/run-1"]', '\(timestamp)', '', 0,
       'CASCADE_RUN_STATUS_IDLE', 'Internal harness', 'CORTEX_TRAJECTORY_SOURCE_CLI'),
      ('noise-agy', '', '["file:///private/var/folders/x/T/bosun-agy-1234"]', '\(timestamp)', '', 0,
       'CASCADE_RUN_STATUS_IDLE', 'Temp agy', 'CORTEX_TRAJECTORY_SOURCE_CLI'),
      ('noise-oc', '', '["file:///tmp/bosun-opencode-test-xyz"]', '\(timestamp)', '', 0,
       'CASCADE_RUN_STATUS_IDLE', 'Temp oc', 'CORTEX_TRAJECTORY_SOURCE_CLI');
      """)

    let items = try AntigravityWorkSource.load(home: home, includeReplies: false)
    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    XCTAssertEqual(Set(byID.keys), ["cli-real", "cli-punct", "desktop-empty"])

    let cliReal = try XCTUnwrap(byID["cli-real"])
    XCTAssertTrue(cliReal.isCLI)
    XCTAssertFalse(cliReal.canNavigateDirectly)
    XCTAssertEqual(cliReal.title, "Fix auth bug")
    XCTAssertEqual(cliReal.resumeCommand, "agy --resume cli-real")

    let cliPunct = try XCTUnwrap(byID["cli-punct"])
    XCTAssertTrue(cliPunct.isCLI)
    XCTAssertEqual(cliPunct.project, "bosun")
    XCTAssertEqual(cliPunct.title, "Antigravity 会话")
    XCTAssertEqual(cliPunct.resumeCommand, "agy --resume cli-punct")

    let desktopEmpty = try XCTUnwrap(byID["desktop-empty"])
    XCTAssertFalse(desktopEmpty.isCLI)
    XCTAssertTrue(desktopEmpty.canNavigateDirectly)
    XCTAssertEqual(desktopEmpty.title, "Antigravity 会话")
    XCTAssertNil(desktopEmpty.reply)

    let noiseQuery = try XCTUnwrap(WorkHistoryQuery("s noise-harness", scope: .all))
    let noiseHistory = try AntigravityWorkSource.load(
      home: home, includeReplies: false, history: noiseQuery)
    XCTAssertTrue(noiseHistory.isEmpty)

    let demoQuery = try XCTUnwrap(WorkHistoryQuery("s cli-real", scope: .all))
    let demoHistory = try AntigravityWorkSource.load(
      home: home, includeReplies: false, history: demoQuery)
    XCTAssertEqual(demoHistory.map(\.id), ["cli-real"])
    XCTAssertEqual(demoHistory.first?.title, "Fix auth bug")
  }

  func testResolvesRunKilledUnreadAndHistoryStatuses() throws {
    try createDatabase()
    try execute("ALTER TABLE conversation_summaries ADD COLUMN killed INTEGER DEFAULT 0;")
    let now = Date(timeIntervalSince1970: 1_797_300_000)
    let iso = ISO8601DateFormatter()
    let recentISO = iso.string(from: now.addingTimeInterval(-600))
    let staleISO = iso.string(from: now.addingTimeInterval(-90_000))
    let recentSec = Int64(now.addingTimeInterval(-600).timeIntervalSince1970)
    let staleSec = Int64(now.addingTimeInterval(-90_000).timeIntervalSince1970)
    try execute(
      """
      INSERT INTO conversation_summaries VALUES
      ('run', 'Running Session', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_RUNNING', '', 0),
      ('busy', 'Busy Session', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_BUSY', '', 0),
      ('cancel', 'Canceling Session', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_CANCELING', '', 0),
      ('killed', 'Killed Running', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_RUNNING', '', 1),
      ('unread', 'Unread Session', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_IDLE', '', 0),
      ('read', 'Read Session', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_IDLE', '', 0),
      ('stale', 'Stale Idle', '[]', '\(staleISO)', '', 0, 'CASCADE_RUN_STATUS_IDLE', '', 0),
      ('unspec', 'Unspecified', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_UNSPECIFIED', '', 0),
      ('empty', 'Empty Status', '[]', '\(recentISO)', '', 0, '', '', 0);
      """)
    let annotations = home.appendingPathComponent(".gemini/antigravity/annotations", isDirectory: true)
    try FileManager.default.createDirectory(at: annotations, withIntermediateDirectories: true)
    try "title:\"Unread\"\nlast_user_view_time:{seconds:\(recentSec - 100) nanos:0}"
      .write(to: annotations.appendingPathComponent("unread.pbtxt"), atomically: true, encoding: .utf8)
    try "title:\"Read\"\nlast_user_view_time:{seconds:\(recentSec + 10) nanos:0}"
      .write(to: annotations.appendingPathComponent("read.pbtxt"), atomically: true, encoding: .utf8)
    try "title:\"Stale\"\nlast_user_view_time:{seconds:\(staleSec - 100) nanos:0}"
      .write(to: annotations.appendingPathComponent("stale.pbtxt"), atomically: true, encoding: .utf8)

    let items = try AntigravityWorkSource.load(home: home, includeReplies: false, now: now)
    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    XCTAssertEqual(byID["run"]?.status, .running)
    XCTAssertEqual(byID["busy"]?.status, .running)
    XCTAssertEqual(byID["cancel"]?.status, .running)
    XCTAssertEqual(byID["killed"]?.status, .ended)
    XCTAssertEqual(byID["unread"]?.status, .unread)
    XCTAssertEqual(byID["unread"]?.hasUnreadResult, true)
    XCTAssertEqual(byID["read"]?.status, .ended)
    XCTAssertEqual(byID["read"]?.hasUnreadResult, false)
    XCTAssertEqual(byID["stale"]?.status, .ended)
    XCTAssertEqual(byID["stale"]?.hasUnreadResult, false)
    XCTAssertEqual(byID["unspec"]?.status, .unknown)
    XCTAssertEqual(byID["empty"]?.status, .unknown)

    let runQuery = try XCTUnwrap(WorkHistoryQuery("s Running Session", scope: .all))
    let runHistory = try AntigravityWorkSource.load(
      home: home, includeReplies: false, history: runQuery, now: now)
    XCTAssertEqual(runHistory.first?.status, .running)

    let unreadQuery = try XCTUnwrap(WorkHistoryQuery("s Unread Session", scope: .all))
    let unreadHistory = try AntigravityWorkSource.load(
      home: home, includeReplies: false, history: unreadQuery, now: now)
    XCTAssertEqual(unreadHistory.first?.status, .unread)
    XCTAssertEqual(unreadHistory.first?.hasUnreadResult, true)
  }

  func testNotFullyIdleTreatsIdleConversationAsRunningWithoutUnread() throws {
    try createDatabase()
    try execute("ALTER TABLE conversation_summaries ADD COLUMN killed INTEGER DEFAULT 0;")
    try execute("ALTER TABLE conversation_summaries ADD COLUMN not_fully_idle DEFAULT 0;")
    let now = Date(timeIntervalSince1970: 1_797_300_000)
    let iso = ISO8601DateFormatter()
    let recentISO = iso.string(from: now.addingTimeInterval(-600))
    let recentSec = Int64(now.addingTimeInterval(-600).timeIntervalSince1970)
    try execute(
      """
      INSERT INTO conversation_summaries VALUES
      ('nfi-int', 'Waiting Background Task', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_IDLE', '', 0, 1),
      ('nfi-text', 'Waiting Text Bool', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_IDLE', '', 0, 'true'),
      ('nfi-killed', 'Killed With Background', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_IDLE', '', 1, 1),
      ('nfi-unspec', 'Unspecified With Background', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_UNSPECIFIED', '', 0, 1),
      ('idle-unread', 'Truly Idle Unread', '[]', '\(recentISO)', '', 0, 'CASCADE_RUN_STATUS_IDLE', '', 0, 0);
      """)
    let annotations = home.appendingPathComponent(".gemini/antigravity/annotations", isDirectory: true)
    try FileManager.default.createDirectory(at: annotations, withIntermediateDirectories: true)
    for id in ["nfi-int", "nfi-text", "nfi-killed", "nfi-unspec", "idle-unread"] {
      try "title:\"\(id)\"\nlast_user_view_time:{seconds:\(recentSec - 100) nanos:0}"
        .write(to: annotations.appendingPathComponent("\(id).pbtxt"), atomically: true, encoding: .utf8)
    }

    let items = try AntigravityWorkSource.load(home: home, includeReplies: false, now: now)
    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    XCTAssertEqual(byID["nfi-int"]?.status, .running)
    XCTAssertEqual(byID["nfi-int"]?.hasUnreadResult, false)
    XCTAssertEqual(byID["nfi-text"]?.status, .running)
    XCTAssertEqual(byID["nfi-text"]?.hasUnreadResult, false)
    XCTAssertEqual(byID["nfi-killed"]?.status, .ended)
    XCTAssertEqual(byID["nfi-killed"]?.hasUnreadResult, false)
    XCTAssertEqual(byID["nfi-unspec"]?.status, .running)
    XCTAssertEqual(byID["nfi-unspec"]?.hasUnreadResult, false)
    XCTAssertEqual(byID["idle-unread"]?.status, .unread)
    XCTAssertEqual(byID["idle-unread"]?.hasUnreadResult, true)

    let historyQuery = try XCTUnwrap(WorkHistoryQuery("s Waiting Background Task", scope: .all))
    let historyItems = try AntigravityWorkSource.load(
      home: home, includeReplies: false, history: historyQuery, now: now)
    XCTAssertEqual(historyItems.first?.status, .running)
    XCTAssertEqual(historyItems.first?.hasUnreadResult, false)
  }

  func testTableWithoutStatusColumnDefaultsToUnknownWithoutSchemaError() throws {
    try FileManager.default.createDirectory(
      at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    XCTAssertEqual(sqlite3_open(databaseURL.path, &database), SQLITE_OK)
    try execute(
      """
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY, title TEXT, workspace_uris TEXT,
        last_modified_time TEXT, parent_conversation_id TEXT, nesting_depth INTEGER);
      INSERT INTO conversation_summaries VALUES
      ('minimal', 'Minimal', '[]', '2026-12-14 02:00:00+00:00', '', 0);
      """)
    let items = try AntigravityWorkSource.load(home: home, includeReplies: false)
    XCTAssertEqual(items.first?.id, "minimal")
    XCTAssertEqual(items.first?.status, .unknown)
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
    XCTAssertThrowsError(try AntigravityWorkSource.load(home: home, includeReplies: false)) {
      error in
      XCTAssertEqual((error as? WorkDatabase.Failure)?.kind, .unsupportedSchema)
    }
  }

  func testOrdinaryRefreshDoesNotCopyDatabaseOrWAL() throws {
    try createDatabase()
    try insertSession()
    for _ in 0..<3 {
      let items = try AntigravityWorkSource.load(
        home: home, includeReplies: false,
        snapshot: { _ in
          XCTFail("A successful metadata query must not copy the source")
          throw WorkDatabase.Failure(kind: .readFailed, operation: .snapshot)
        })
      XCTAssertEqual(items.map(\.id), ["top"])
    }
    try execute("PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;")
    try execute(
      "UPDATE conversation_summaries SET title = 'Changed' WHERE conversation_id = 'top';")
    let items = try AntigravityWorkSource.load(
      home: home, includeReplies: false,
      snapshot: { _ in
        XCTFail("A readable live WAL must not be copied")
        throw WorkDatabase.Failure(kind: .readFailed, operation: .snapshot)
      })
    XCTAssertEqual(items.first?.title, "Changed")
    try execute("ALTER TABLE conversation_summaries RENAME COLUMN nesting_depth TO old_depth;")
    XCTAssertThrowsError(
      try AntigravityWorkSource.load(
        home: home, includeReplies: false,
        snapshot: { _ in
          XCTFail("An unsupported schema must not trigger a copy")
          throw WorkDatabase.Failure(kind: .readFailed, operation: .snapshot)
        })
    ) { error in
      XCTAssertEqual((error as? WorkDatabase.Failure)?.kind, .unsupportedSchema)
    }
  }

  func testEmptyTableIsSuccessfulButMissingFieldAndParentSchemaAreNot() throws {
    try createDatabase()
    XCTAssertTrue(try AntigravityWorkSource.load(home: home, includeReplies: false).isEmpty)
    try execute("ALTER TABLE conversation_summaries RENAME COLUMN nesting_depth TO old_depth;")
    assertFailure(.unsupportedSchema)
    try execute("ALTER TABLE conversation_summaries RENAME COLUMN old_depth TO nesting_depth;")
    try execute("CREATE TABLE conversation_parents (conversation_id TEXT);")
    assertFailure(.unsupportedSchema)
    try execute("ALTER TABLE conversation_parents ADD COLUMN parent_id TEXT;")
    XCTAssertTrue(try AntigravityWorkSource.load(home: home, includeReplies: false).isEmpty)
  }

  func testReadOnlyWALDatabaseWithoutSidecarsLoadsWithoutCreatingThem() throws {
    try createDatabase()
    try insertSession()
    try execute("PRAGMA journal_mode = WAL;")
    sqlite3_close(database)
    database = nil
    XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path + "-wal"))
    let before = try Data(contentsOf: databaseURL)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o444], ofItemAtPath: databaseURL.path)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o555], ofItemAtPath: databaseURL.deletingLastPathComponent().path)
    var copies = 0
    for _ in 0..<3 {
      let items = try AntigravityWorkSource.load(
        home: home, includeReplies: false,
        snapshot: { url in
          copies += 1
          return try WorkDatabase(snapshotOf: url)
        })
      XCTAssertEqual(items.map(\.id), ["top"])
    }
    XCTAssertEqual(copies, 1, "An unchanged fallback must not recopy the database on every refresh")
    XCTAssertEqual(try Data(contentsOf: databaseURL), before)
    XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path + "-wal"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path + "-shm"))
  }

  func testCommittedWALRecordsAreIncludedWithoutChangingSourceData() throws {
    try createDatabase()
    try execute("PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;")
    try execute("PRAGMA wal_checkpoint(TRUNCATE);")
    try insertSession()
    let urls = ["", "-wal"].map { URL(fileURLWithPath: databaseURL.path + $0) }
    let before = try urls.map { try Data(contentsOf: $0) }
    let items = try AntigravityWorkSource.load(home: home, includeReplies: true)
    XCTAssertEqual(items.map(\.id), ["top"])
    XCTAssertEqual(items.first?.status, .unknown)
    XCTAssertNil(items.first?.reply)
    XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, before)
  }

  func testFallbackCacheInvalidatesAfterSourceUpdateAndPermissionFailure() throws {
    try createDatabase()
    try insertSession()
    try execute("PRAGMA journal_mode = WAL;")
    sqlite3_close(database)
    database = nil
    var copies = 0
    let snapshot: (URL) throws -> WorkDatabase = { url in
      copies += 1
      return try WorkDatabase(snapshotOf: url)
    }
    XCTAssertEqual(
      try AntigravityWorkSource.load(home: home, includeReplies: false, snapshot: snapshot).first?
        .title, "Private title")
    XCTAssertEqual(copies, 1)
    XCTAssertEqual(sqlite3_open(databaseURL.path, &database), SQLITE_OK)
    try execute(
      "UPDATE conversation_summaries SET title = 'Updated' WHERE conversation_id = 'top';")
    try execute("PRAGMA wal_checkpoint(TRUNCATE);")
    XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
    database = nil
    // Reproduce missing sidecars only after checkpointing and closing this fixture.
    for suffix in ["-wal", "-shm"] {
      let file = URL(fileURLWithPath: databaseURL.path + suffix)
      if FileManager.default.fileExists(atPath: file.path) {
        try FileManager.default.removeItem(at: file)
      }
    }
    XCTAssertEqual(
      try AntigravityWorkSource.load(home: home, includeReplies: false, snapshot: snapshot).first?
        .title, "Updated")
    XCTAssertEqual(copies, 2)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: databaseURL.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
    }
    assertFailure(.inaccessible)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
    XCTAssertEqual(
      try AntigravityWorkSource.load(home: home, includeReplies: false, snapshot: snapshot).first?
        .title, "Updated")
    XCTAssertEqual(copies, 3)
  }

  func testUnreadableDatabaseRecoversWithoutAppearingEmpty() throws {
    try createDatabase()
    try insertSession()
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: databaseURL.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
    }
    assertFailure(.inaccessible)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
    XCTAssertEqual(
      try AntigravityWorkSource.load(home: home, includeReplies: false).map(\.id), ["top"])
  }

  @MainActor
  func testIndexIsolatesAntigravityFailureAndClearsItAfterRecovery() async throws {
    try createDatabase()
    try insertSession()
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let session = SearchSession()
    let window = WindowItem(processIdentifier: 1, applicationName: "Editor", title: "Window")
    session.replaceWindows(with: [window])
    let fixtureHome = try XCTUnwrap(home)
    let index = WorkIndex(
      session: session, defaults: defaults,
      load: { source, _ in
        if source == .antigravity {
          return try AntigravityWorkSource.load(home: fixtureHome, includeReplies: false)
        }
        return [
          WorkItem(
            source: source, id: "other", project: "demo", title: "Test", status: .unread,
            updated: Date())
        ]
      })
    let totalSources = WorkSource.allCases.count
    index.refresh()
    try await eventually { session.workItems.count == totalSources }
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: databaseURL.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
    }
    index.refresh()
    try await eventually { session.workWarning == "暂不可用 · Antigravity（无法访问）" }
    XCTAssertEqual(session.workItems.count, totalSources - 1)
    XCTAssertFalse(session.workItems.contains { $0.source == .antigravity })
    session.updateQuery("w Window")
    XCTAssertEqual(session.visibleWindows, [window])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
    index.refresh()
    try await eventually { session.workItems.count == totalSources && session.workWarning.isEmpty }
    XCTAssertEqual(session.visibleWindows, [window])
    XCTAssertEqual(session.workItems.first { $0.source == .antigravity }?.id, "top")
  }

  func testHistoryKeepsSnapshotFallbackAndDoesNotReuseRecentOrOtherQueryResults() throws {
    try createDatabase()
    try insertSession()
    for index in 0..<35 {
      try execute(
        "INSERT INTO conversation_summaries VALUES ('new-\(index)', 'Recent', '[]', '2026-12-15T02:00:00Z', '', 0, '', '')"
      )
    }
    try execute("PRAGMA journal_mode = WAL;")
    sqlite3_close(database)
    database = nil
    let before = try Data(contentsOf: databaseURL)
    var copies = 0
    let snapshot: (URL) throws -> WorkDatabase = { url in
      copies += 1
      return try WorkDatabase(snapshotOf: url)
    }
    let recent = try AntigravityWorkSource.load(
      home: home, includeReplies: false, snapshot: snapshot)
    XCTAssertEqual(recent.count, 30)
    XCTAssertFalse(recent.contains { $0.id == "top" })
    let query = try XCTUnwrap(WorkHistoryQuery("s top", scope: .all))
    for _ in 0..<2 {
      let old = try AntigravityWorkSource.load(
        home: home, includeReplies: false, history: query, snapshot: snapshot)
      XCTAssertEqual(old.map(\.id), ["top"])
    }
    XCTAssertEqual(copies, 2)
    let missing = try XCTUnwrap(WorkHistoryQuery("s missing", scope: .all))
    XCTAssertTrue(
      try AntigravityWorkSource.load(
        home: home, includeReplies: false, history: missing, snapshot: snapshot
      ).isEmpty)
    XCTAssertEqual(
      try AntigravityWorkSource.load(home: home, includeReplies: false, snapshot: snapshot).count,
      30)
    XCTAssertEqual(copies, 4)
    XCTAssertEqual(try Data(contentsOf: databaseURL), before)
    XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path + "-wal"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path + "-shm"))
  }

  private func insertSession() throws {
    try execute("CREATE TABLE conversation_parents (conversation_id TEXT, parent_id TEXT);")
    try execute(
      """
      INSERT INTO conversation_summaries VALUES
      ('top', 'Private title', '[]', '2026-12-14 02:00:00+00:00', '', 0, '', 'Private body'),
      ('child', 'Child', '[]', '2026-12-14 02:00:00+00:00', 'top', 1, '', ''),
      ('mapped', 'Child', '[]', '2026-12-14 02:00:00+00:00', '', 0, '', '');
      INSERT INTO conversation_parents VALUES ('mapped', 'top');
      """)
  }

  private func assertFailure(
    _ kind: WorkDatabase.Failure.Kind, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertThrowsError(
      try AntigravityWorkSource.load(home: home, includeReplies: false), file: file, line: line
    ) { error in
      XCTAssertEqual((error as? WorkDatabase.Failure)?.kind, kind, file: file, line: line)
    }
  }

  @MainActor
  private func eventually(_ match: () -> Bool) async throws {
    for _ in 0..<100 {
      if match() { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail("Index did not publish expected results")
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
