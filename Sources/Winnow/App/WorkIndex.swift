import Foundation

@MainActor
final class WorkIndex {
  private let session: SearchSession
  private let defaults: UserDefaults
  private var scans: [WorkSource: Task<Void, Never>] = [:]
  private var entries: [WorkSource: [WorkItem]] = [:]
  private var failures: [WorkSource: String] = [:]
  private var sourceWarnings: [WorkSource: [String]] = [:]
  private var classifications: [String: (updated: Date, needsReply: Bool)] = [:]
  private var scoring: Task<Void, Never>?
  private var pending: [WorkItem] = []
  private var jevOffline = false
  private var retryAfter = Date.distantPast
  private let classify: (String) async throws -> Bool
  private let load: @Sendable (WorkSource, Bool) throws -> WorkSourceSnapshot

  init(
    session: SearchSession, defaults: UserDefaults = .standard,
    load: (@Sendable (WorkSource, Bool) throws -> [WorkItem])? = nil,
    loadSnapshot: (@Sendable (WorkSource, Bool) throws -> WorkSourceSnapshot)? = nil,
    classify: @escaping (String) async throws -> Bool = { try await JevClassifier().needsReply($0) }
  ) {
    self.session = session
    self.defaults = defaults
    self.load =
      loadSnapshot ?? { source, replies in
        if let load { return WorkSourceSnapshot(items: try load(source, replies)) }
        return try source.loadSnapshot(
          home: FileManager.default.homeDirectoryForCurrentUser, includeReplies: replies)
      }
    self.classify = classify
  }

  var usesJev: Bool { defaults.bool(forKey: "work.useJev") }

  func enabled(_ source: WorkSource) -> Bool {
    !defaults.bool(forKey: "work.disabled.\(source.rawValue)")
  }

  func toggle(_ source: WorkSource?) {
    if let source {
      defaults.set(enabled(source), forKey: "work.disabled.\(source.rawValue)")
    } else {
      defaults.set(!usesJev, forKey: "work.useJev")
    }
    scans.values.forEach { $0.cancel() }
    scans.removeAll()
    scoring?.cancel()
    scoring = nil
    pending.removeAll()
    classifications.removeAll()
    failures.removeAll()
    sourceWarnings.removeAll()
    entries.removeAll()
    retryAfter = .distantPast
    jevOffline = false
    publish()
    refresh()
  }

  func refresh() {
    let replies = usesJev && retryAfter <= Date()
    for source in WorkSource.allCases where enabled(source) && scans[source] == nil {
      scans[source] = Task { [weak self, load] in
        let result = await Task.detached(priority: .utility) {
          Result { try load(source, replies) }
        }.value
        guard let self, !Task.isCancelled else { return }
        self.scans[source] = nil
        switch result {
        case .success(let snapshot):
          let items = snapshot.items
          self.sourceWarnings[source] = snapshot.warnings
          self.pending.removeAll { $0.source == source }
          self.entries[source] = items.map { entry in
            var item = entry
            item.reply = nil
            return item
          }
          self.classifications = self.classifications.filter { key, value in
            !key.hasPrefix(source.rawValue + "/")
              || items.contains {
                $0.key == key && $0.updated == value.updated && self.eligible($0)
              }
          }
          if replies && self.usesJev {
            self.pending += items.filter {
              self.eligible($0) && $0.reply != nil && self.classifications[$0.key] == nil
            }
          }
          self.failures[source] = nil
        case .failure(let error):
          self.entries[source] = nil
          self.pending.removeAll { $0.source == source }
          self.failures[source] = (error as? WorkDatabase.Failure)?.kind.label ?? "读取失败"
          self.sourceWarnings[source] = nil
        }
        self.publish()
        self.scoreReplies()
      }
    }
  }

  private func eligible(_ item: WorkItem) -> Bool {
    (item.status == .ended || item.status == .unread)
      && abs(item.updated.timeIntervalSinceNow) < 86400
  }

  private func scoreReplies() {
    guard scoring == nil, !pending.isEmpty, retryAfter <= Date() else { return }
    scoring = Task { [weak self] in
      guard let self else { return }
      defer { if !Task.isCancelled { self.scoring = nil } }
      while !pending.isEmpty {
        let item = pending.removeFirst()
        guard !Task.isCancelled, let text = item.reply else { return }
        if classifications[item.key]?.updated == item.updated { continue }
        do {
          let needsReply = try await self.classify(text)
          guard !Task.isCancelled else { return }
          guard
            self.entries[item.source]?.contains(where: {
              $0.key == item.key && $0.updated == item.updated && self.eligible($0)
            }) == true
          else { continue }
          self.classifications[item.key] = (item.updated, needsReply)
          self.jevOffline = false
        } catch {
          guard !Task.isCancelled else { return }
          self.jevOffline = true
          self.pending.removeAll()
          self.retryAfter = Date().addingTimeInterval(60)
          self.publish()
          return
        }
        self.publish()
      }
    }
  }

  private func publish() {
    let items = entries.values.flatMap { $0 }.map { entry in
      var item = entry
      item.reply = nil
      if let result = classifications[item.key], result.updated == item.updated,
        result.needsReply, eligible(item)
      {
        item.observedStatus = item.status
        item.status = .possible
      }
      return item
    }.sorted { left, right in
      if left.status != right.status { return left.status.rawValue < right.status.rawValue }
      if left.updated != right.updated { return left.updated > right.updated }
      return left.key < right.key
    }
    var warnings = failures.map { "\($0.key.rawValue)（\($0.value)）" }.sorted()
    if jevOffline { warnings.append("jev") }
    var messages = warnings.isEmpty ? [] : ["暂不可用 · " + warnings.joined(separator: "、")]
    for source in WorkSource.allCases {
      let notes = sourceWarnings[source] ?? []
      if !notes.isEmpty { messages.append(source.rawValue + " · " + notes.joined(separator: "；")) }
    }
    let legacyCount = items.filter(\.assigneeLegacyFallback).count
    let information = legacyCount == 0 ? "" : "Bosun · \(legacyCount) 项按旧任务规则兼容归属"
    session.replaceWork(items, warning: messages.joined(separator: "；"), information: information)
  }
}
