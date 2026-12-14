import Foundation

enum WorkPersonalState: Equatable, Sendable {
  case none
  case viewed(at: Date)
  case snoozed(until: Date)
  case pendingVerification(since: Date)
  case restored(at: Date)
  case resolved
  case superseded

  var defersAction: Bool {
    switch self {
    case .snoozed, .pendingVerification: true
    default: false
    }
  }

  var label: String {
    switch self {
    case .none: "尚未标记"
    case .viewed: "已查看"
    case .snoozed: "稍后处理"
    case .pendingVerification: "待核实"
    case .restored: "已恢复处理"
    case .resolved: "来源已解除"
    case .superseded: "已被新请求替换"
    }
  }
}

struct WorkRequestIdentity: Codable, Hashable, Sendable {
  let source: WorkSource
  let resourceID: String
  let workspaceKey: String?
  let requestID: String

  var key: String {
    [source.rawValue, workspaceKey ?? "", resourceID, requestID]
      .map { "\($0.utf8.count):\($0)" }.joined()
  }
}

struct WorkPersonalRecord: Codable, Equatable, Identifiable, Sendable {
  enum Resolution: String, Codable, Sendable {
    case active, pendingVerification, restored, resolved, superseded
  }

  let identity: WorkRequestIdentity
  var viewedAt: Date?
  var snoozedUntil: Date?
  var changedAt: Date
  var resolution: Resolution = .active
  var inferred = false
  var id: String { identity.key }

  func state(at now: Date) -> WorkPersonalState {
    switch resolution {
    case .resolved: return .resolved
    case .superseded: return .superseded
    case .restored: return .restored(at: changedAt)
    case .pendingVerification: return .pendingVerification(since: changedAt)
    case .active:
      if let until = snoozedUntil {
        return until > now ? .snoozed(until: until) : .pendingVerification(since: until)
      }
      return viewedAt.map { .viewed(at: $0) } ?? .none
    }
  }
}

// Only opaque identifiers, local disposition and timestamps are persisted. No WorkItem/body/URL.
@MainActor
final class WorkPersonalStore {
  private struct FileState: Codable {
    let version: Int
    let records: [WorkPersonalRecord]
  }

  private let fileURL: URL?
  private(set) var records: [String: WorkPersonalRecord] = [:]

  static var defaultURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/Winnow/work-personal-state.json")
  }

  init(fileURL: URL? = nil) throws {
    self.fileURL = fileURL
    guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
    let state = try JSONDecoder().decode(FileState.self, from: Data(contentsOf: fileURL))
    guard state.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
    for record in state.records {
      guard records.updateValue(record, forKey: record.id) == nil else {
        throw CocoaError(.fileReadCorruptFile)
      }
    }
  }

  func setViewed(_ identity: WorkRequestIdentity, at now: Date) throws {
    var record = records[identity.key] ?? WorkPersonalRecord(identity: identity, changedAt: now)
    guard record.viewedAt == nil else { return }
    record.viewedAt = now
    record.changedAt = now
    try save(record)
  }

  func snooze(_ identity: WorkRequestIdentity, until: Date, at now: Date, inferred: Bool = false)
    throws
  {
    var record = records[identity.key] ?? WorkPersonalRecord(identity: identity, changedAt: now)
    record.snoozedUntil = until
    record.inferred = inferred
    record.changedAt = now
    record.resolution = .active
    try save(record)
  }

  func requestRestore(_ identity: WorkRequestIdentity, at now: Date) throws {
    guard var record = records[identity.key], record.snoozedUntil != nil else { return }
    record.snoozedUntil = now
    record.changedAt = now
    record.resolution = .pendingVerification
    try save(record)
  }

  func markDue(at now: Date) throws {
    var updated = records
    for (key, var record) in records where record.resolution == .active {
      if let until = record.snoozedUntil, until <= now {
        record.resolution = .pendingVerification
        record.changedAt = now
        updated[key] = record
      }
    }
    try persist(updated)
  }

  func reconcile(source: WorkSource, items: [WorkItem], at now: Date) throws {
    var updated = records
    for (key, var record) in records
    where record.identity.source == source && record.snoozedUntil != nil {
      guard record.resolution == .active || record.resolution == .pendingVerification else {
        continue
      }
      let matchingResource = items.first {
        $0.id == record.identity.resourceID && $0.workspaceKey == record.identity.workspaceKey
      }
      let resolution: WorkPersonalRecord.Resolution?
      if let item = matchingResource, let identity = item.requestIdentity {
        if identity != record.identity {
          resolution = .superseded
        } else if item.factStatus == .unknown {
          resolution = now >= record.snoozedUntil! ? .pendingVerification : nil
        } else if record.inferred && item.factStatus == .ended && !item.hasReplyAssessment {
          resolution = now >= record.snoozedUntil! ? .pendingVerification : nil
        } else if !item.needsPersonalAttention {
          resolution = .resolved
        } else {
          resolution = now >= record.snoozedUntil! ? .restored : nil
        }
      } else {
        // Absence from a capped/partial index is not proof that a request was resolved.
        resolution = now >= record.snoozedUntil! ? .pendingVerification : nil
      }
      if let resolution, record.resolution != resolution {
        record.resolution = resolution
        record.changedAt = now
        updated[key] = record
      }
    }
    try persist(updated)
  }

  private func save(_ record: WorkPersonalRecord) throws {
    var updated = records
    updated[record.id] = record
    try persist(updated)
  }

  private func persist(_ updated: [String: WorkPersonalRecord]) throws {
    guard updated != records else { return }
    if let fileURL {
      let data = try JSONEncoder().encode(
        FileState(version: 1, records: updated.values.sorted { $0.id < $1.id }))
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try data.write(to: fileURL, options: .atomic)
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
    records = updated
  }
}
