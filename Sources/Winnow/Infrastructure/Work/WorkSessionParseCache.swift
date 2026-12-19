import Darwin
import Foundation

/// 基于文件签名（设备、inode、大小、mtime、ctime）的有界解析缓存。
/// 用于避免每 30 秒刷新时重复读取和解析未变化的会话文件；
/// 也会缓存 `nil`（如 SDK 自动调用、sidechain 或损坏文件）。
final class WorkSessionParseCache<Value>: @unchecked Sendable {
  struct FileSignature: Equatable {
    let device: dev_t
    let inode: UInt64
    let size: off_t
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let changedSeconds: Int64
    let changedNanoseconds: Int64

    static func current(for url: URL) -> FileSignature? {
      var info = stat()
      let result = url.withUnsafeFileSystemRepresentation { path in
        guard let path else { return Int32(-1) }
        return stat(path, &info)
      }
      guard result == 0 else { return nil }
      return FileSignature(
        device: info.st_dev,
        inode: UInt64(info.st_ino),
        size: info.st_size,
        modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
        modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
        changedSeconds: Int64(info.st_ctimespec.tv_sec),
        changedNanoseconds: Int64(info.st_ctimespec.tv_nsec)
      )
    }
  }

  private enum Entry {
    case empty
    case value(Value)
  }

  private struct Record {
    let signature: FileSignature
    let entry: Entry
  }

  private let capacity: Int
  private let lock = NSLock()
  private var records: [String: Record] = [:]
  private var insertionOrder: [String] = []

  init(capacity: Int = 1_024) {
    self.capacity = max(1, capacity)
  }

  func value(for url: URL, parse: () -> Value?) -> Value? {
    let key = url.path
    guard let signature = FileSignature.current(for: url) else {
      return parse()
    }

    lock.lock()
    if let existing = records[key], existing.signature == signature {
      lock.unlock()
      switch existing.entry {
      case .empty: return nil
      case .value(let value): return value
      }
    }
    lock.unlock()

    let parsed = parse()
    let entry: Entry = parsed.map(Entry.value) ?? .empty

    lock.lock()
    defer { lock.unlock() }
    if records[key] == nil {
      if records.count >= capacity {
        let evicted = insertionOrder.removeFirst()
        records.removeValue(forKey: evicted)
      }
      insertionOrder.append(key)
    }
    records[key] = Record(signature: signature, entry: entry)
    return parsed
  }

  func removeAll() {
    lock.lock()
    records.removeAll(keepingCapacity: true)
    insertionOrder.removeAll(keepingCapacity: true)
    lock.unlock()
  }
}
