import AppKit
import Foundation

@MainActor
final class WorkIndex {
  private let session: SearchSession
  private let personalStore: WorkPersonalStore
  private let now: () -> Date
  private let schedulesPersonalRefresh: Bool
  private var personalStorageError: Error?
  private var publishedPersonalRecords: [String: WorkPersonalRecord] = [:]
  private var expiryTimer: Timer?
  private var wakeObserver: NSObjectProtocol?
  private(set) var allItems: [WorkItem] = []
  private(set) var availableItems: [WorkItem] = []

  var deferredRequests: [WorkPersonalRecord] {
    personalStore.records.values.filter {
      $0.snoozedUntil != nil && $0.resolution != .restored
    }.sorted { $0.changedAt > $1.changedAt }
  }

  var personalStateWarning: String {
    personalStorageError == nil ? "" : "个人状态无法读取或保存，请检查本机存储；来源事实未改变"
  }
  private struct WorkHookSyntheticEntry {
    let source: WorkSource
    let sessionID: String
    var workspace: String?
    var status: WorkStatus
    var reason: String?
    var updatedAt: Date
    var expiresAt: Date
    var isCLI: Bool
  }

  private let defaults: UserDefaults
  private var scans: [WorkSource: Task<Void, Never>] = [:]
  private var entries: [WorkSource: [WorkItem]] = [:]
  private var failures: [WorkSource: String] = [:]
  private var sourceWarnings: [WorkSource: [String]] = [:]
  private var classifications: [String: (updated: Date, requestKey: String?, needsReply: Bool)] =
    [:]
  private var scoring: Task<Void, Never>?
  private var pending: [WorkItem] = []
  private var hookOverlays: [String: WorkHookSignal] = [:]
  private var syntheticItems: [String: WorkHookSyntheticEntry] = [:]
  private var terminalHints: [String: WorkHookTerminalHintEntry] = [:]
  private let terminalHintStoreHome: URL?
  private var pendingRefreshes: [WorkSource: DispatchWorkItem] = [:]
  private let hookProgressGrace: TimeInterval = 2.0
  private var classifierOffline = false
  private var classifierUnavailableReason: String?
  private var retryAfter = Date.distantPast
  private let classify: (String) async throws -> Bool
  private let load: @Sendable (WorkSource, Bool) throws -> WorkSourceSnapshot

  init(
    session: SearchSession, defaults: UserDefaults = .standard,
    load: (@Sendable (WorkSource, Bool) throws -> [WorkItem])? = nil,
    loadSnapshot: (@Sendable (WorkSource, Bool) throws -> WorkSourceSnapshot)? = nil,
    classify: @escaping (String) async throws -> Bool = {
      try await ReplyClassifier().needsReply($0)
    },
    personalStore: WorkPersonalStore? = nil, now: @escaping () -> Date = Date.init,
    schedulesPersonalRefresh: Bool = true,
    terminalHintStoreHome: URL? = nil
  ) {
    self.now = now
    self.schedulesPersonalRefresh = schedulesPersonalRefresh
    self.terminalHintStoreHome =
      terminalHintStoreHome
      ?? (load == nil && loadSnapshot == nil ? FileManager.default.homeDirectoryForCurrentUser : nil)
    if let personalStore {
      self.personalStore = personalStore
    } else {
      do {
        self.personalStore = try WorkPersonalStore(
          fileURL: load == nil && loadSnapshot == nil ? WorkPersonalStore.defaultURL : nil)
      } catch {
        self.personalStore = try! WorkPersonalStore()
        self.personalStorageError = error
      }
    }
    if let hintHome = self.terminalHintStoreHome {
      self.terminalHints = WorkHookTerminalHintStore.load(home: hintHome, now: now())
    }
    self.session = session
    self.defaults = defaults
    self.load =
      loadSnapshot ?? { source, replies in
        if let load { return WorkSourceSnapshot(items: try load(source, replies)) }
        return try source.loadSnapshot(
          home: FileManager.default.homeDirectoryForCurrentUser, includeReplies: replies)
      }
    self.classify = classify
    if schedulesPersonalRefresh {
      wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
      ) { [weak self] _ in Task { @MainActor in self?.recheckDeferred() } }
    }
  }

  deinit {
    expiryTimer?.invalidate()
    pendingRefreshes.values.forEach { $0.cancel() }
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
  }

  enum PersonalActionError: LocalizedError {
    case unsupported, stale, invalidDate, unavailable
    var errorDescription: String? {
      switch self {
      case .unsupported: "来源未提供稳定请求版本，暂不能保存这次请求的个人状态。"
      case .stale: "请求已变化或暂不可用，请刷新后重新选择。"
      case .invalidDate: "请选择晚于当前时间的稍后处理时间。"
      case .unavailable: "个人状态存储不可用，本次操作未生效。"
      }
    }
  }

  func markViewed(_ item: WorkItem) throws {
    let identity = try currentIdentity(item)
    try personalStore.setViewed(identity, at: now())
    publish()
  }

  func snooze(_ item: WorkItem, until: Date) throws {
    let identity = try currentIdentity(item)
    guard until.timeIntervalSince1970.isFinite, until > now() else {
      throw PersonalActionError.invalidDate
    }
    try personalStore.snooze(identity, until: until, at: now(), inferred: item.status == .possible)
    publish()
  }

  func restore(_ item: WorkItem) throws {
    guard let identity = item.requestIdentity else { throw PersonalActionError.unsupported }
    try restore(identity)
  }

  func restore(_ identity: WorkRequestIdentity) throws {
    guard personalStorageError == nil else { throw PersonalActionError.unavailable }
    guard let record = personalStore.records[identity.key],
      record.resolution == .active || record.resolution == .pendingVerification
    else { throw PersonalActionError.stale }
    try personalStore.requestRestore(identity, at: now())
    publish()
    scans[identity.source]?.cancel()
    scans[identity.source] = nil
    refresh()
  }

  private func currentIdentity(_ item: WorkItem) throws -> WorkRequestIdentity {
    guard personalStorageError == nil else { throw PersonalActionError.unavailable }
    guard let identity = item.requestIdentity else { throw PersonalActionError.unsupported }
    guard
      allItems.contains(where: {
        $0.key == item.key && $0.requestIdentity == identity && $0.needsPersonalAttention
      }), enabled(item.source), failures[item.source] == nil
    else { throw PersonalActionError.stale }
    return identity
  }

  func recheckDeferred() {
    let currentNow = now()
    hookOverlays = hookOverlays.filter { !$0.value.isExpired(at: currentNow) }
    syntheticItems = syntheticItems.filter { $0.value.expiresAt > currentNow }
    terminalHints = WorkHookTerminalHintStore.prune(terminalHints, now: currentNow)
    let sources = Set(
      deferredRequests.filter {
        $0.snoozedUntil.map { $0 <= currentNow } == true
          && ($0.resolution == .active || $0.resolution == .pendingVerification)
      }.map { $0.identity.source })
    for source in sources {
      scans[source]?.cancel()
      scans[source] = nil
    }
    do { try personalStore.markDue(at: currentNow) } catch { personalStorageError = error }
    publish()
    refresh()
  }

  var usesReplyClassification: Bool {
    defaults.bool(forKey: SettingsStore.useReplyClassificationKey)
  }

  func enabled(_ source: WorkSource) -> Bool {
    !defaults.bool(forKey: "work.disabled.\(source.rawValue)")
  }

  func setReplyClassificationEnabled(_ enabled: Bool) {
    defaults.set(enabled, forKey: SettingsStore.useReplyClassificationKey)
    let rawBackend = defaults.string(forKey: SettingsStore.replyClassifierBackendKey) ?? ""
    if !enabled || rawBackend != ReplyClassifierBackend.localGGUF.rawValue {
      Task { await LocalGGUFClassifier.shared.unload() }
    }
    resetAndRefresh()
  }

  func toggle(_ source: WorkSource?) {
    guard let source else {
      setReplyClassificationEnabled(!usesReplyClassification)
      return
    }
    defaults.set(enabled(source), forKey: "work.disabled.\(source.rawValue)")
    pendingRefreshes[source]?.cancel()
    pendingRefreshes.removeValue(forKey: source)
    let prefix = source.rawValue + "/"
    hookOverlays = hookOverlays.filter { !$0.key.hasPrefix(prefix) }
    syntheticItems = syntheticItems.filter { !$0.key.hasPrefix(prefix) }
    resetAndRefresh()
  }

  private func resetAndRefresh() {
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
    classifierOffline = false
    classifierUnavailableReason = nil
    publish()
    refresh()
  }

  func scheduleRefresh(for source: WorkSource, delay: TimeInterval = 0.2) {
    guard enabled(source) else { return }
    pendingRefreshes[source]?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.pendingRefreshes.removeValue(forKey: source)
      self.refresh(sources: [source])
    }
    pendingRefreshes[source] = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  func ingestHookEvent(_ event: WorkHookEvent) {
    ingestHookEvents([event])
  }

  func ingestHookEvents(_ events: [WorkHookEvent]) {
    var touchedSources = Set<WorkSource>()
    var needsPublish = false
    // 几乎每个事件都带终端信息；整批处理完再写一次文件，而不是每个事件写一次。
    var terminalHintsChanged = false
    defer {
      if terminalHintsChanged { persistTerminalHints(now: now()) }
    }
    for event in events {
      guard enabled(event.source) else { continue }
      let key = "\(event.source.rawValue)/\(event.sessionID)"
      if let existing = hookOverlays[key], event.occurredAt < existing.occurredAt {
        continue
      }
      if let existingSynth = syntheticItems[key], event.occurredAt < existingSynth.updatedAt {
        continue
      }

      let currentNow = now()
      if let terminal = event.terminal {
        terminalHints[key] = WorkHookTerminalHintEntry(hint: terminal, updatedAt: event.occurredAt)
        terminalHintsChanged = true
      }

      let hasSnapshotItem = entries[event.source]?.contains(where: { $0.key == key }) == true

      switch event.kind {
      case .waitingPermission, .waitingInput, .blocked, .running:
        let signal = WorkHookSignal(
          kind: event.kind,
          requestID: event.requestID,
          reason: event.reason,
          occurredAt: event.occurredAt)
        if !signal.isExpired(at: currentNow) {
          hookOverlays[key] = signal
        }
        if !hasSnapshotItem {
          let synthStatus: WorkStatus =
            switch event.kind {
            case .waitingPermission, .waitingInput: .waiting
            case .blocked: .blocked
            case .running: .running
            case .turnEnded, .cleared, .sessionEnded: .unknown
            }
          let synthTTL: TimeInterval =
            switch event.kind {
            case .waitingPermission: 2 * 3600
            case .waitingInput, .blocked, .running: 24 * 3600
            case .turnEnded: 24 * 3600
            case .cleared, .sessionEnded: 0
            }
          let expiresAt = event.occurredAt.addingTimeInterval(synthTTL)
          if expiresAt > currentNow {
            let previous = syntheticItems[key]
            let workspace = event.workspace ?? previous?.workspace
            let isCLI =
              (previous?.isCLI == true)
              || event.source == .claudeCode || event.source == .geminiCLI
              || event.terminal != nil
            syntheticItems[key] = WorkHookSyntheticEntry(
              source: event.source,
              sessionID: event.sessionID,
              workspace: workspace,
              status: synthStatus,
              reason: event.reason,
              updatedAt: event.occurredAt,
              expiresAt: expiresAt,
              isCLI: isCLI)
          }
          scheduleRefresh(for: event.source, delay: 0.2)
        }
      case .cleared:
        if let existing = hookOverlays[key],
          let incomingRequest = event.requestID, !incomingRequest.isEmpty,
          let existingRequest = existing.requestID, !existingRequest.isEmpty,
          incomingRequest != existingRequest,
          event.occurredAt <= existing.occurredAt
        {
          continue
        }
        hookOverlays.removeValue(forKey: key)
        if var synth = syntheticItems[key] {
          synth.status = .running
          synth.reason = nil
          synth.updatedAt = event.occurredAt
          synth.expiresAt = event.occurredAt.addingTimeInterval(24 * 3600)
          if let workspace = event.workspace { synth.workspace = workspace }
          syntheticItems[key] = synth
        }
        scheduleRefresh(for: event.source, delay: 0.2)
      case .turnEnded:
        hookOverlays.removeValue(forKey: key)
        if !hasSnapshotItem {
          let expiresAt = event.occurredAt.addingTimeInterval(24 * 3600)
          if expiresAt > currentNow {
            let previous = syntheticItems[key]
            let workspace = event.workspace ?? previous?.workspace
            let isCLI =
              (previous?.isCLI == true)
              || event.source == .claudeCode || event.source == .geminiCLI
              || event.terminal != nil
            syntheticItems[key] = WorkHookSyntheticEntry(
              source: event.source,
              sessionID: event.sessionID,
              workspace: workspace,
              status: .ended,
              reason: nil,
              updatedAt: event.occurredAt,
              expiresAt: expiresAt,
              isCLI: isCLI)
          }
        }
        scheduleRefresh(for: event.source, delay: 0.2)
      case .sessionEnded:
        hookOverlays.removeValue(forKey: key)
        syntheticItems.removeValue(forKey: key)
        if terminalHints.removeValue(forKey: key) != nil {
          persistTerminalHints(now: currentNow)
        }
        scheduleRefresh(for: event.source, delay: 0.2)
      }

      if entries[event.source] != nil
        || syntheticItems.values.contains(where: { $0.source == event.source })
        || event.kind == .sessionEnded
      {
        touchedSources.insert(event.source)
        needsPublish = true
      }
    }

    if needsPublish {
      for source in touchedSources {
        reconcilePersonalState(for: source)
      }
      publish()
    }
  }

  func refresh(sources: Set<WorkSource>? = nil) {
    let replies = usesReplyClassification && retryAfter <= Date()
    for source in WorkSource.allCases
    where enabled(source) && scans[source] == nil && (sources == nil || sources!.contains(source)) {
      scans[source] = Task { [weak self, load] in
        let worker = Task.detached(priority: .utility) {
          Result { try load(source, replies) }
        }
        let result = await withTaskCancellationHandler {
          await worker.value
        } onCancel: {
          worker.cancel()
        }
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
          self.pruneHookOverlays(for: source, snapshotItems: items)
          self.classifications = self.classifications.filter { key, value in
            !key.hasPrefix(source.rawValue + "/")
              || items.contains {
                $0.key == key && self.assessmentMatches($0, value.updated, value.requestKey)
                  && self.eligible($0)
              }
          }
          if replies && self.usesReplyClassification {
            self.pending += items.filter {
              self.eligible($0) && $0.reply != nil && self.classifications[$0.key] == nil
            }
          }
          self.failures[source] = nil
          self.reconcilePersonalState(for: source)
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
        if let result = classifications[item.key],
          assessmentMatches(item, result.updated, result.requestKey)
        {
          continue
        }
        do {
          let needsReply = try await self.classify(text)
          guard !Task.isCancelled else { return }
          guard
            self.entries[item.source]?.contains(where: {
              $0.key == item.key && self.assessmentMatches($0, item.updated, item.requestKey)
                && self.eligible($0)
            }) == true
          else { continue }
          self.classifications[item.key] = (item.updated, item.requestKey, needsReply)
          if self.personalStorageError == nil {
            try self.personalStore.reconcile(
              source: item.source,
              items: self.entries[item.source, default: []].map(self.assessed), at: self.now())
          }
          self.classifierOffline = false
          self.classifierUnavailableReason = nil
        } catch {
          guard !Task.isCancelled else { return }
          self.classifierOffline = true
          self.pending.removeAll()
          if let classificationError = error as? ReplyClassifier.ClassificationError {
            self.classifierUnavailableReason = classificationError.shortReason
            self.retryAfter = Date().addingTimeInterval(classificationError.isPermanent ? 300 : 60)
          } else {
            self.classifierUnavailableReason = nil
            self.retryAfter = Date().addingTimeInterval(60)
          }
          self.publish()
          return
        }
        self.publish()
      }
    }
  }

  private func assessmentMatches(_ item: WorkItem, _ updated: Date, _ requestKey: String?) -> Bool {
    if let current = item.requestKey { return current == requestKey }
    return item.updated == updated
  }

  private func pruneHookOverlays(for source: WorkSource, snapshotItems: [WorkItem]) {
    let prefix = source.rawValue + "/"
    let currentNow = now()
    let itemsByKey = Dictionary(
      snapshotItems.map { ($0.key, $0) },
      uniquingKeysWith: { first, _ in first })
    hookOverlays = hookOverlays.filter { key, signal in
      guard key.hasPrefix(prefix) else { return true }
      if signal.isExpired(at: currentNow) { return false }
      if let item = itemsByKey[key],
        item.updated > signal.occurredAt.addingTimeInterval(hookProgressGrace)
      {
        return false
      }
      return true
    }
    syntheticItems = syntheticItems.filter { key, synth in
      guard key.hasPrefix(prefix) else { return true }
      if synth.expiresAt <= currentNow { return false }
      return itemsByKey[key] == nil
    }
  }

  private func reconcilePersonalState(for source: WorkSource) {
    guard personalStorageError == nil, let items = entries[source] else { return }
    do {
      try personalStore.reconcile(
        source: source, items: items.map(assessed), at: now())
    } catch { personalStorageError = error }
  }

  private func assessed(_ entry: WorkItem) -> WorkItem {
    var item = entry
    let currentNow = now()
    if let signal = hookOverlays[entry.key],
      !signal.isExpired(at: currentNow),
      entry.updated <= signal.occurredAt.addingTimeInterval(hookProgressGrace)
    {
      switch signal.kind {
      case .waitingPermission, .waitingInput:
        item.observedStatus = nil
        item.status = .waiting
        item.hasReplyAssessment = false
        item.requestID = signal.requestIdentityToken
        item.statusReason = signal.reason ?? item.statusReason
        return item
      case .blocked:
        item.observedStatus = nil
        item.status = .blocked
        item.requestID = signal.requestIdentityToken
        item.statusReason = signal.reason ?? item.statusReason
        return item
      case .running:
        if item.factStatus != .running {
          item.observedStatus = nil
          item.status = .running
          item.hasUnreadResult = false
        }
        return item
      case .turnEnded, .cleared, .sessionEnded:
        break
      }
    }
    if let result = classifications[item.key],
      assessmentMatches(item, result.updated, result.requestKey),
      eligible(item)
    {
      item.hasReplyAssessment = true
      if result.needsReply {
        item.observedStatus = item.status
        item.status = .possible
      }
    }
    return item
  }

  private func publish() {
    let currentNow = now()
    let previousDeferredItems = allItems.filter { $0.personalState.defersAction }
    let snapshotItems = entries.values.flatMap { $0 }
    let snapshotKeys = Set(snapshotItems.map(\.key))
    let activeSyntheticItems: [WorkItem] = syntheticItems.compactMap { key, synth in
      guard !snapshotKeys.contains(key),
        synth.expiresAt > currentNow,
        enabled(synth.source)
      else { return nil }
      return synthesizeWorkItem(from: synth)
    }
    let items = (snapshotItems + activeSyntheticItems).map { entry in
      var item = entry
      item.reply = nil
      if let hintEntry = terminalHints[item.key],
        currentNow.timeIntervalSince(hintEntry.updatedAt) < WorkHookTerminalHintStore.maxAge
      {
        item.terminalHint = hintEntry.hint
      }
      item = assessed(item)
      if let identity = item.requestIdentity,
        let record = personalStore.records[identity.key]
      {
        item.personalState = record.state(at: currentNow)
      }
      return item
    }.sorted { left, right in
      if left.status != right.status { return left.status.rawValue < right.status.rawValue }
      if left.updated != right.updated { return left.updated > right.updated }
      return left.key < right.key
    }
    allItems = WorkItem.unique(items)
    availableItems = allItems.filter { !$0.personalState.defersAction }
    let warnings = failures.map { "\($0.key.rawValue)（\($0.value)）" }.sorted()
    var messages = warnings.isEmpty ? [] : ["暂不可用 · " + warnings.joined(separator: "、")]
    for source in WorkSource.allCases {
      let notes = sourceWarnings[source] ?? []
      if !notes.isEmpty { messages.append(source.rawValue + " · " + notes.joined(separator: "；")) }
    }
    if !personalStateWarning.isEmpty { messages.append(personalStateWarning) }
    var infos: [String] = []
    if classifierOffline {
      if let reason = classifierUnavailableReason {
        infos.append("回复推断暂不可用（\(reason)）")
      } else {
        infos.append("回复推断暂不可用")
      }
    }
    let legacyCount = allItems.filter(\.assigneeLegacyFallback).count
    if legacyCount > 0 {
      infos.append("Bosun · \(legacyCount) 项按旧任务规则兼容归属")
    }
    let information = infos.joined(separator: "；")
    let centerChanged =
      allItems.filter { $0.personalState.defersAction } != previousDeferredItems
      || publishedPersonalRecords != personalStore.records
    publishedPersonalRecords = personalStore.records
    session.replaceWork(
      availableItems, warning: messages.joined(separator: "；"), information: information,
      notifyUnchanged: centerChanged)
    scheduleExpiry()
  }

  private func scheduleExpiry() {
    expiryTimer?.invalidate()
    expiryTimer = nil
    guard schedulesPersonalRefresh else { return }
    let currentNow = now()
    let personalDeadlines = personalStore.records.values
      .filter { $0.resolution == .active }
      .compactMap(\.snoozedUntil)
      .filter { $0 > currentNow }
    let hookDeadlines = hookOverlays.values
      .map(\.expiresAt)
      .filter { $0 > currentNow }
    let syntheticDeadlines = syntheticItems.values
      .map(\.expiresAt)
      .filter { $0 > currentNow }
    guard let deadline = (personalDeadlines + hookDeadlines + syntheticDeadlines).min() else {
      return
    }
    expiryTimer = Timer.scheduledTimer(
      withTimeInterval: max(0.05, deadline.timeIntervalSince(currentNow)), repeats: false
    ) {
      [weak self] _ in Task { @MainActor in self?.recheckDeferred() }
    }
    expiryTimer?.tolerance = 0.5
  }

  private func persistTerminalHints(now currentNow: Date) {
    guard let terminalHintStoreHome else { return }
    terminalHints = WorkHookTerminalHintStore.prune(terminalHints, now: currentNow)
    WorkHookTerminalHintStore.save(terminalHints, home: terminalHintStoreHome, now: currentNow)
  }

  private func synthesizeWorkItem(from synth: WorkHookSyntheticEntry) -> WorkItem {
    let workspace = synth.workspace?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let project: String
    let workspaces: [String]
    if !workspace.isEmpty {
      if let root = WorkAssociationWorkspace.repositoryRoot(for: workspace) {
        let name = root.lastPathComponent
        project = name.isEmpty ? synth.source.rawValue : name
        workspaces = root.path != workspace ? [workspace, root.path] : [workspace]
      } else {
        let name = URL(fileURLWithPath: workspace).lastPathComponent
        project = name.isEmpty || name == "/" ? synth.source.rawValue : name
        workspaces = [workspace]
      }
    } else {
      project = synth.source.rawValue
      workspaces = []
    }
    return WorkItem(
      source: synth.source,
      id: synth.sessionID,
      project: project,
      title: "\(synth.source.rawValue) · \(synth.sessionID.suffix(8))",
      status: synth.status,
      updated: synth.updatedAt,
      reply: nil,
      url: nil,
      workspaces: workspaces,
      statusReason: synth.reason,
      isCLI: synth.isCLI)
  }
}
