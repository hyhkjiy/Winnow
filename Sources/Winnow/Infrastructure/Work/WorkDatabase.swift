import Darwin
import Foundation
import SQLite3

final class WorkDatabase {
  struct Failure: Error, Equatable {
    enum Kind: String {
      case inaccessible, busy, unsupportedSchema, corrupt, readFailed

      var label: String {
        switch self {
        case .inaccessible: "无法访问"
        case .busy: "暂时占用"
        case .unsupportedSchema: "结构不支持"
        case .corrupt: "数据损坏"
        case .readFailed: "读取失败"
        }
      }
    }

    enum Operation: String { case open, snapshot, prepare, bind, step }

    let kind: Kind
    let operation: Operation
    var sqliteCode: Int32? = nil

    var canRetryWithSnapshot: Bool {
      guard let sqliteCode else { return false }
      return sqliteCode & 0xff == SQLITE_CANTOPEN || sqliteCode & 0xff == SQLITE_READONLY
    }

    // Never retain SQLite messages, SQL, values or paths in a diagnostic error.
    static func capture(_ handle: OpaquePointer?, operation: Operation) -> Self {
      let code = sqlite3_extended_errcode(handle)
      let kind: Kind
      switch code & 0xff {
      case SQLITE_BUSY, SQLITE_LOCKED: kind = .busy
      case SQLITE_CANTOPEN, SQLITE_PERM, SQLITE_AUTH, SQLITE_READONLY: kind = .inaccessible
      case SQLITE_CORRUPT, SQLITE_NOTADB: kind = .corrupt
      default: kind = .readFailed
      }
      return Self(kind: kind, operation: operation, sqliteCode: code)
    }
  }

  private let handle: OpaquePointer
  private let snapshotDirectory: URL?

  convenience init(url: URL) throws {
    try self.init(url: url, snapshotDirectory: nil, immutable: false)
  }

  /// Opens a WAL database read-only with `immutable=1` only when no `-wal`, `-shm`, or `-journal`
  /// sidecars exist. Returns `nil` if any sidecar is present. Avoids copying large idle databases.
  static func openImmutableIfCheckpointed(at url: URL) throws -> WorkDatabase? {
    let resolved = url.resolvingSymlinksInPath()
    guard try stamp(resolved) != nil else { return nil }
    guard FileManager.default.isReadableFile(atPath: resolved.path) else {
      throw Failure(kind: .inaccessible, operation: .open, sqliteCode: SQLITE_CANTOPEN)
    }
    for suffix in sidecarSuffixes {
      if try stamp(URL(fileURLWithPath: resolved.path + suffix)) != nil {
        return nil
      }
    }
    return try WorkDatabase(url: resolved, snapshotDirectory: nil, immutable: true)
  }

  // Copy the main file AND its journal from a stable interval. SQLite may create/rebuild
  // WAL sidecars even for a read-only connection; that must only happen in our private copy.
  convenience init(snapshotOf url: URL) throws {
    let directory = try Self.makeSnapshot(of: url)
    do {
      try self.init(
        url: directory.appendingPathComponent("metadata.db"),
        snapshotDirectory: directory,
        immutable: false)
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }

  private init(url: URL, snapshotDirectory: URL?, immutable: Bool = false) throws {
    var connection: OpaquePointer?
    // readonly_shm keeps the fast path from updating the source WAL index/read marks.
    let path =
      if snapshotDirectory != nil {
        url.path
      } else if immutable {
        url.absoluteString + "?mode=ro&immutable=1"
      } else {
        url.absoluteString + "?mode=ro&readonly_shm=1"
      }
    let flags =
      snapshotDirectory == nil
      ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READWRITE
    guard sqlite3_open_v2(path, &connection, flags, nil) == SQLITE_OK, let connection else {
      let error = Failure.capture(connection, operation: .open)
      sqlite3_close(connection)
      throw error
    }
    sqlite3_busy_timeout(connection, 100)
    // READWRITE is limited to our copy for WAL recovery. Queries remain read-only.
    if sqlite3_exec(connection, "PRAGMA query_only = ON", nil, nil, nil) != SQLITE_OK {
      let error = Failure.capture(connection, operation: .prepare)
      sqlite3_close(connection)
      throw error
    }
    handle = connection
    self.snapshotDirectory = snapshotDirectory
  }

  deinit {
    sqlite3_close(handle)
    if let snapshotDirectory { try? FileManager.default.removeItem(at: snapshotDirectory) }
  }

  func rows(_ sql: String, bindings: [String] = []) throws -> [[String: String]] {
    var statement: OpaquePointer?
    let prepared = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
    defer { sqlite3_finalize(statement) }
    guard prepared == SQLITE_OK, let statement else {
      throw Failure.capture(handle, operation: .prepare)
    }
    guard sqlite3_stmt_readonly(statement) != 0 else {
      throw Failure(kind: .readFailed, operation: .prepare, sqliteCode: SQLITE_READONLY)
    }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (offset, text) in bindings.enumerated() {
      guard sqlite3_bind_text(statement, Int32(offset + 1), text, -1, transient) == SQLITE_OK else {
        throw Failure.capture(handle, operation: .bind)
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
      default: throw Failure.capture(handle, operation: .step)
      }
    }
  }

  static func exists(at url: URL) throws -> Bool { try stamp(url) != nil }

  struct Version: Equatable {
    fileprivate let source: URL
    fileprivate let files: [Stamp?]
  }

  private static let sidecarSuffixes = ["-wal", "-shm", "-journal"]
  private static let suffixes = ["", "-wal", "-journal"]

  static func version(of url: URL) throws -> Version {
    let source = url.resolvingSymlinksInPath()
    return try Version(
      source: source,
      files: suffixes.map {
        try stamp(URL(fileURLWithPath: source.path + $0))
      })
  }

  fileprivate struct Stamp: Equatable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let changedSeconds: Int64
    let changedNanoseconds: Int64
  }

  private static func stamp(_ url: URL) throws -> Stamp? {
    var info = stat()
    guard stat(url.path, &info) == 0 else {
      if errno == ENOENT { return nil }
      throw Failure(kind: .inaccessible, operation: .snapshot)
    }
    guard info.st_mode & S_IFMT == S_IFREG else {
      throw Failure(kind: .inaccessible, operation: .snapshot)
    }
    return Stamp(
      device: info.st_dev, inode: UInt64(info.st_ino), size: info.st_size,
      modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
      modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
      changedSeconds: Int64(info.st_ctimespec.tv_sec),
      changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
  }

  private static func cloneFile(from source: URL, to destination: URL) throws {
    let result = source.withUnsafeFileSystemRepresentation { sourcePath in
      destination.withUnsafeFileSystemRepresentation { destinationPath -> Int32 in
        guard let sourcePath, let destinationPath else { return -1 }
        return copyfile(sourcePath, destinationPath, nil, copyfile_flags_t(COPYFILE_CLONE))
      }
    }
    guard result == 0 else {
      throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: source.path])
    }
  }

  private static func makeSnapshot(of url: URL) throws -> URL {
    for _ in 0..<3 {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      do {
        try FileManager.default.createDirectory(
          at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let before = try version(of: url)
        let files = suffixes.map { URL(fileURLWithPath: before.source.path + $0) }
        guard before.files[0] != nil else {
          throw Failure(kind: .inaccessible, operation: .snapshot)
        }
        do {
          for (index, file) in files.enumerated() where before.files[index] != nil {
            let suffix = suffixes[index]
            let copy = directory.appendingPathComponent("metadata.db" + suffix)
            // 先解析软链，避免把链接本身复制过来；APFS 上 COPYFILE_CLONE 走 clonefile，
            // 几十到上百 MB 的库也接近 O(1)，不必整体读进内存再写出。
            try cloneFile(from: file.resolvingSymlinksInPath(), to: copy)
            try FileManager.default.setAttributes(
              [.posixPermissions: 0o600], ofItemAtPath: copy.path)
          }
        } catch {
          // A sidecar can disappear during checkpoint/rotation. Retry only a changed source.
          if try version(of: url) == before { throw error }
          try? FileManager.default.removeItem(at: directory)
          continue
        }
        if try version(of: url) == before {
          return directory
        }
        try? FileManager.default.removeItem(at: directory)
      } catch {
        try? FileManager.default.removeItem(at: directory)
        if let failure = error as? Failure { throw failure }
        throw Failure(kind: .inaccessible, operation: .snapshot)
      }
    }
    throw Failure(kind: .busy, operation: .snapshot)
  }
}
