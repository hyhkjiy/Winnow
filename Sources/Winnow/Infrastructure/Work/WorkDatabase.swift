import Foundation
import SQLite3

final class WorkDatabase {
  private let handle: OpaquePointer

  init(url: URL) throws {
    var connection: OpaquePointer?
    guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
      let connection
    else {
      sqlite3_close(connection)
      throw CocoaError(.fileReadUnknown)
    }
    handle = connection
    sqlite3_busy_timeout(handle, 100)
  }

  deinit { sqlite3_close(handle) }

  func rows(_ sql: String, bindings: [String] = []) throws -> [[String: String]] {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
      throw CocoaError(.fileReadCorruptFile)
    }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (offset, text) in bindings.enumerated() {
      guard sqlite3_bind_text(statement, Int32(offset + 1), text, -1, transient) == SQLITE_OK else {
        throw CocoaError(.fileReadUnknown)
      }
    }
    var result: [[String: String]] = []
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_DONE: return result
      case SQLITE_ROW:
        var row: [String: String] = [:]
        for index in 0..<sqlite3_column_count(statement) {
          if let value = sqlite3_column_text(statement, index) {
            row[String(cString: sqlite3_column_name(statement, index))] = String(cString: value)
          }
        }
        result.append(row)
      default: throw CocoaError(.fileReadUnknown)
      }
    }
  }
}
