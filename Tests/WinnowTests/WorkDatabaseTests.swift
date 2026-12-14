import Foundation
import SQLite3
import XCTest

@testable import Winnow

final class WorkDatabaseTests: XCTestCase {
  private var directory: URL!
  private var url: URL!
  private var writer: OpaquePointer?

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    url = directory.appendingPathComponent("source.db")
    XCTAssertEqual(sqlite3_open(url.path, &writer), SQLITE_OK)
    try execute("CREATE TABLE sample (value TEXT); INSERT INTO sample VALUES ('checkpointed');")
  }

  override func tearDownWithError() throws {
    sqlite3_close(writer)
    writer = nil
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    try FileManager.default.removeItem(at: directory)
  }

  func testMissingAndCorruptDatabasesHaveSafeErrorCategories() throws {
    XCTAssertThrowsError(try WorkDatabase(url: directory.appendingPathComponent("missing"))) {
      error in
      let failure = error as? WorkDatabase.Failure
      XCTAssertEqual(failure?.kind, .inaccessible)
      XCTAssertEqual(failure?.operation, .open)
      XCTAssertEqual(failure?.sqliteCode.map { $0 & 0xff }, SQLITE_CANTOPEN)
    }
    let corrupt = directory.appendingPathComponent("corrupt.db")
    try Data("private path and body".utf8).write(to: corrupt)
    let database = try WorkDatabase(url: corrupt)
    XCTAssertThrowsError(try database.rows("SELECT * FROM sample")) { error in
      XCTAssertEqual((error as? WorkDatabase.Failure)?.kind, .corrupt)
    }
  }

  func testLockedDatabaseIsBusyAndCanBeReadAfterUnlock() throws {
    let database = try WorkDatabase(url: url)
    try execute("BEGIN EXCLUSIVE;")
    XCTAssertThrowsError(try database.rows("SELECT value FROM sample")) { error in
      XCTAssertEqual((error as? WorkDatabase.Failure)?.kind, .busy)
      XCTAssertEqual((error as? WorkDatabase.Failure)?.sqliteCode.map { $0 & 0xff }, SQLITE_BUSY)
    }
    try execute("ROLLBACK;")
    XCTAssertEqual(try database.rows("SELECT value FROM sample"), [["value": "checkpointed"]])
  }

  func testSnapshotIncludesUncheckpointedWALWithoutSourceSHMAndRejectsWrites() throws {
    try execute(
      "PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0; PRAGMA wal_checkpoint(TRUNCATE);")
    try execute("INSERT INTO sample VALUES ('wal-only');")
    let source = directory.appendingPathComponent("frozen.db")
    try Data(contentsOf: url).write(to: source)
    try Data(contentsOf: URL(fileURLWithPath: url.path + "-wal")).write(
      to: URL(fileURLWithPath: source.path + "-wal"))
    let before = try ["", "-wal"].map {
      try Data(contentsOf: URL(fileURLWithPath: source.path + $0))
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
    var snapshot: WorkDatabase? = try WorkDatabase(snapshotOf: source)
    XCTAssertEqual(
      try snapshot?.rows("SELECT value FROM sample ORDER BY value"),
      [["value": "checkpointed"], ["value": "wal-only"]])
    XCTAssertThrowsError(try snapshot?.rows("DELETE FROM sample"))
    XCTAssertEqual(try snapshot?.rows("PRAGMA query_only"), [["query_only": "1"]])
    let file = try XCTUnwrap(snapshot?.rows("PRAGMA database_list").first?["file"])
    let privateDirectory = URL(fileURLWithPath: file).deletingLastPathComponent()
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: privateDirectory.path)[.posixPermissions]
        as? Int,
      0o700)
    snapshot = nil
    XCTAssertFalse(FileManager.default.fileExists(atPath: privateDirectory.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path + "-shm"))
    XCTAssertEqual(
      try ["", "-wal"].map { try Data(contentsOf: URL(fileURLWithPath: source.path + $0)) }, before)
  }

  func testSnapshotFollowsSymlinkAndItsWALWithoutWritingThroughIt() throws {
    try execute(
      "PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0; PRAGMA wal_checkpoint(TRUNCATE);")
    try execute("INSERT INTO sample VALUES ('wal-only');")
    let link = directory.appendingPathComponent("link.db")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
    let files = ["", "-wal", "-shm"].map { URL(fileURLWithPath: url.path + $0) }
    let before = try files.map { try Data(contentsOf: $0) }
    let database = try WorkDatabase(snapshotOf: link)
    XCTAssertEqual(
      try database.rows("SELECT value FROM sample ORDER BY value"),
      [["value": "checkpointed"], ["value": "wal-only"]])
    XCTAssertThrowsError(try database.rows("INSERT INTO sample VALUES ('changed')"))
    XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, before)
  }

  func testHotRollbackJournalIsRecoveredOnlyInPrivateCopy() throws {
    try execute("PRAGMA cache_size = 1; BEGIN; UPDATE sample SET value = 'uncommitted';")
    // Force dirty pages out while the source transaction remains uncommitted.
    try execute("CREATE TABLE spill (body BLOB); INSERT INTO spill VALUES (zeroblob(100000));")
    let files = ["", "-journal"].map { URL(fileURLWithPath: url.path + $0) }
    let before = try files.map { try Data(contentsOf: $0) }
    let database = try WorkDatabase(snapshotOf: url)
    XCTAssertEqual(try database.rows("SELECT value FROM sample"), [["value": "checkpointed"]])
    XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, before)
    try execute("ROLLBACK;")
  }

  private func execute(_ sql: String) throws {
    guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else {
      throw NSError(domain: "WorkDatabaseFixture", code: 1)
    }
  }
}
