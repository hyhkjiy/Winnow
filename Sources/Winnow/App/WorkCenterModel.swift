import Combine
import Foundation

enum WorkCenterSection: String, CaseIterable {
  case attention = "待我处理"
  case possible = "可能需回复"
  case unread = "未读结果"
  case review = "待验收"
  case running = "运行中"
  case sessions = "全部会话"
  case snoozed = "稍后处理"

  func includes(_ item: WorkItem) -> Bool {
    if item.personalState.defersAction { return self == .snoozed }
    return switch self {
    case .attention: item.factStatus == .waiting || item.factStatus == .blocked
    case .possible: item.status == .possible
    case .unread: item.factStatus == .unread || item.hasUnreadResult
    case .review: item.factStatus == .review
    case .running: item.factStatus == .running
    case .sessions: item.source != .bosun
    case .snoozed: false
    }
  }
}

enum WorkCenterDestination: Hashable {
  case needsAttention
  case running
  case project(String)
  case allSessions
  case snoozed
}

struct WorkCenterListGroup: Identifiable, Equatable {
  let id: String
  let title: String
  let items: [WorkItem]
}

enum WorkPeriod: String, CaseIterable {
  case all = "不限时间"
  case day = "过去 24 小时"
  case week = "过去 7 天"

  var cutoff: Date {
    switch self {
    case .all: .distantPast
    case .day: Date().addingTimeInterval(-86400)
    case .week: Date().addingTimeInterval(-7 * 86400)
    }
  }
}

@MainActor
final class WorkCenterModel: ObservableObject {
  @Published var destination = WorkCenterDestination.needsAttention {
    didSet {
      if !suppressFilter { filter() }
    }
  }
  @Published var attentionFilter: WorkCenterSection? = nil {
    didSet {
      if !suppressFilter { filter() }
    }
  }
  @Published var project: String? {
    didSet { filterIfNeeded(changed: oldValue != project) }
  }
  @Published var source: WorkSource? {
    didSet { filterIfNeeded(changed: oldValue != source) }
  }
  @Published var period = WorkPeriod.all {
    didSet { filterIfNeeded(changed: oldValue != period) }
  }
  @Published var query = "" {
    didSet { filterIfNeeded(changed: oldValue != query) }
  }
  @Published var selection: String? {
    didSet {
      if !suppressSelectionSync, oldValue != selection {
        updateSelectedMetadata()
      }
    }
  }
  @Published private(set) var items: [WorkItem] = []
  @Published private(set) var groupedItems: [WorkCenterListGroup] = []
  @Published private(set) var projectSummaries: [WorkProjectSummary] = []
  @Published private(set) var activeProjectWindows: [WindowItem] = []
  @Published private(set) var selectedRelatedWindows: [WindowItem] = []
  @Published private(set) var selectedDisplayPaths: [String] = []
  /// 只供 model 内部推导关联窗口；视图不直接读取，因此不发布变化，避免窗口刷新导致整页重建。
  private(set) var windows: [WindowItem] = []
  @Published private(set) var coverage = ""
  @Published private(set) var deferred: [WorkPersonalRecord] = []
  @Published private(set) var actionMessage = ""
  @Published private(set) var attentionTotalCount = 0
  @Published private(set) var blockedTotalCount = 0
  @Published private(set) var runningTotalCount = 0
  @Published private(set) var stalledRunningCount = 0
  @Published var isWindowVisible = false

  private weak var index: WorkIndex?
  private var projectIndex = WorkProjectResolver.Index(summaries: [], itemProjectIDs: [:])
  private var attentionSubcounts: [WorkCenterSection: Int] = [:]
  private var snapshot: [WorkItem] = []
  private var suppressFilter = false
  private var suppressSelectionSync = false

  var supportsPersonalActions: Bool { index != nil }
  var selectedDeferred: WorkPersonalRecord? { deferred.first { $0.id == selection } }
  var displayedCount: Int { destination == .snoozed ? deferred.count : items.count }

  var section: WorkCenterSection {
    get {
      switch destination {
      case .needsAttention: attentionFilter ?? .attention
      case .running: .running
      case .project, .allSessions: .sessions
      case .snoozed: .snoozed
      }
    }
    set {
      suppressFilter = true
      switch newValue {
      case .attention, .possible, .unread, .review:
        destination = .needsAttention
        attentionFilter = newValue
      case .running:
        destination = .running
        attentionFilter = nil
      case .sessions:
        destination = .allSessions
        attentionFilter = nil
      case .snoozed:
        destination = .snoozed
        attentionFilter = nil
      }
      suppressFilter = false
      filter()
    }
  }

  var activeProjectSummary: WorkProjectSummary? {
    guard case .project(let id) = destination else { return nil }
    return projectSummaries.first { $0.id == id }
  }

  var activeProjectSources: [WorkSource] {
    guard case .project(let id) = destination else { return [] }
    let available = Set(
      snapshot.filter { !$0.personalState.defersAction && projectIndex.matches($0, projectID: id) }
        .map(\.source))
    return WorkSource.allCases.filter { available.contains($0) }
  }

  func attentionSubcount(_ filter: WorkCenterSection) -> Int {
    attentionSubcounts[filter] ?? 0
  }

  func relatedWindows(for item: WorkItem) -> [WindowItem] {
    let refs = WorkProjectResolver.projectRefs(for: item)
    var seen = Set<UUID>()
    var result: [WindowItem] = []
    for ref in refs {
      let summary = projectSummaries.first { $0.id == ref.id }
      let matches = WorkProjectResolver.matchingWindows(
        for: summary?.name ?? ref.name,
        canonicalPath: summary?.canonicalPath ?? ref.canonicalPath,
        in: windows)
      for window in matches where seen.insert(window.id).inserted {
        result.append(window)
      }
    }
    if result.isEmpty, !item.project.isEmpty {
      return WorkProjectResolver.matchingWindows(
        for: item.project, canonicalPath: nil, in: windows)
    }
    return result
  }

  func bind(to index: WorkIndex) {
    self.index = index
    refreshPersonalState()
  }

  func item(for record: WorkPersonalRecord) -> WorkItem? {
    snapshot.first { $0.requestIdentity == record.identity }
  }

  func markViewed(_ item: WorkItem) {
    perform { try index?.markViewed(item) }
  }

  func snooze(_ item: WorkItem, until: Date) {
    perform { try index?.snooze(item, until: until) }
  }

  func restore(_ record: WorkPersonalRecord) {
    perform { try index?.restore(record.identity) }
  }

  private func perform(_ action: () throws -> Void) {
    guard index != nil else {
      let msg = "个人状态入口尚未连接，请重新打开工作中心。"
      if actionMessage != msg { actionMessage = msg }
      return
    }
    do {
      try action()
      if !actionMessage.isEmpty { actionMessage = "" }
      refreshPersonalState()
    } catch {
      let msg = error.localizedDescription
      if actionMessage != msg { actionMessage = msg }
    }
  }

  private func refreshPersonalState() {
    if let index { snapshot = index.allItems }
    rebuildSummaries()
    filter()
  }

  var projects: [String] {
    var names = Set(snapshot.map(\.project))
    if let project { names.insert(project) }
    return names.filter { !$0.isEmpty }.sorted()
  }

  var selected: WorkItem? { items.first { $0.key == selection } }

  func replace(_ updated: [WorkItem], warning: String, disabled: [WorkSource]) {
    let nextSnapshot = WorkItem.unique(index?.allItems ?? updated)
    var messages = ["每个会话来源最多 30 条近期记录 · Bosun 仅含关注事项"]
    if !disabled.isEmpty {
      messages.append("已关闭 · " + disabled.map(\.rawValue).joined(separator: "、"))
    }
    if !warning.isEmpty { messages.append(warning) }
    let nextCoverage = messages.joined(separator: "\n")
    if coverage != nextCoverage { coverage = nextCoverage }

    let snapshotChanged = nextSnapshot != snapshot
    snapshot = nextSnapshot
    let needsTimeReevaluation =
      destination == .snoozed
      || snapshot.contains(where: { $0.factStatus == .running })
      || period != .all
    guard snapshotChanged || needsTimeReevaluation else { return }

    rebuildSummaries()
    filter()
  }

  func replaceWindows(_ updated: [WindowItem]) {
    guard windows != updated else { return }
    windows = updated
    updateActiveProjectWindows()
    updateSelectedMetadata()
  }

  func openDestination(_ target: WorkCenterDestination) {
    suppressFilter = true
    query = ""
    project = nil
    source = nil
    period = .all
    attentionFilter = nil
    destination = target
    suppressFilter = false
    filter()
  }

  /// 一次性清空所有筛选条件，只触发一次过滤。
  func clearFilters() {
    suppressFilter = true
    project = nil
    source = nil
    query = ""
    period = .all
    attentionFilter = nil
    suppressFilter = false
    filter()
  }

  private func filterIfNeeded(changed: Bool) {
    guard changed, !suppressFilter else { return }
    filter()
  }

  func focus(_ target: WorkCenterSection, selecting key: String? = nil) {
    suppressFilter = true
    query = ""
    project = nil
    source = nil
    period = .all
    suppressFilter = false
    section = target
    if let key, items.contains(where: { $0.key == key }) { selection = key }
  }

  private func rebuildSummaries() {
    let now = Date()
    let active = snapshot.filter { !$0.personalState.defersAction }
    projectIndex = WorkProjectResolver.buildIndex(for: snapshot, at: now)
    if projectSummaries != projectIndex.summaries {
      projectSummaries = projectIndex.summaries
    }
    let nextAttentionTotal = active.filter(\.isActionableAttention).count
    if attentionTotalCount != nextAttentionTotal {
      attentionTotalCount = nextAttentionTotal
    }
    let nextBlockedTotal = active.filter {
      $0.factStatus == .waiting || $0.factStatus == .blocked
    }.count
    if blockedTotalCount != nextBlockedTotal {
      blockedTotalCount = nextBlockedTotal
    }
    let running = active.filter { $0.factStatus == .running }
    let nextRunningTotal = running.count
    if runningTotalCount != nextRunningTotal {
      runningTotalCount = nextRunningTotal
    }
    let nextStalledRunning = running.filter { $0.isStalledRunning(at: now) }.count
    if stalledRunningCount != nextStalledRunning {
      stalledRunningCount = nextStalledRunning
    }
    var subcounts: [WorkCenterSection: Int] = [:]
    for filter in [WorkCenterSection.attention, .possible, .unread, .review] {
      subcounts[filter] = active.filter(filter.includes).count
    }
    attentionSubcounts = subcounts

    if case .project(let id) = destination, !projectSummaries.contains(where: { $0.id == id }) {
      suppressFilter = true
      destination = .needsAttention
      attentionFilter = nil
      suppressFilter = false
    }
    updateActiveProjectWindows()
  }

  private func filter() {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let cutoff = period.cutoff
    let now = Date()
    if destination == .snoozed {
      let nextDeferred = (index?.deferredRequests ?? []).filter { record in
        let item = item(for: record)
        return (source == nil || source == record.identity.source)
          && (project == nil || project == item?.project)
          && record.changedAt >= cutoff
          && (term.isEmpty
            || [
              record.identity.resourceID, record.identity.source.rawValue,
              item?.title ?? "",
            ].contains { $0.localizedCaseInsensitiveContains(term) })
      }
      if deferred != nextDeferred { deferred = nextDeferred }
      if !items.isEmpty { items = [] }
      if !groupedItems.isEmpty { groupedItems = [] }
      updateActiveProjectWindows()
      suppressSelectionSync = true
      if !nextDeferred.contains(where: { $0.id == selection }), selection != nextDeferred.first?.id {
        selection = nextDeferred.first?.id
      }
      suppressSelectionSync = false
      updateSelectedMetadata()
      return
    }
    if !deferred.isEmpty { deferred = [] }
    let filtered = snapshot.filter { item in
      matchesDestination(item) && (project == nil || project == item.project)
        && (source == nil || source == item.source) && item.updated >= cutoff
        && (term.isEmpty
          || [item.title, item.project, item.id, item.statusReason ?? "", item.gitBranch ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(term) })
    }
    let grouped = group(filtered, at: now)
    let ordered = grouped.flatMap(\.items)
    let keys = Set(ordered.map(\.key))
    var next = selection
    if let selection, !keys.contains(selection),
      let index = items.firstIndex(where: { $0.key == selection })
    {
      next =
        items.dropFirst(index + 1).first { keys.contains($0.key) }?.key
        ?? items.prefix(index).last { keys.contains($0.key) }?.key
    }
    if items != ordered { items = ordered }
    if groupedItems != grouped { groupedItems = grouped }
    updateActiveProjectWindows()
    if next.map(keys.contains) != true { next = ordered.first?.key }
    suppressSelectionSync = true
    if selection != next { selection = next }
    suppressSelectionSync = false
    updateSelectedMetadata()
  }

  private func updateActiveProjectWindows() {
    let next: [WindowItem]
    if let summary = activeProjectSummary {
      next = WorkProjectResolver.matchingWindows(
        for: summary.name, canonicalPath: summary.canonicalPath, in: windows)
    } else {
      next = []
    }
    if activeProjectWindows != next {
      activeProjectWindows = next
    }
  }

  private func updateSelectedMetadata() {
    guard destination != .snoozed, let item = selected else {
      if !selectedRelatedWindows.isEmpty { selectedRelatedWindows = [] }
      if !selectedDisplayPaths.isEmpty { selectedDisplayPaths = [] }
      return
    }
    let nextWindows = relatedWindows(for: item)
    if selectedRelatedWindows != nextWindows {
      selectedRelatedWindows = nextWindows
    }
    let nextPaths = displayPaths(for: item)
    if selectedDisplayPaths != nextPaths {
      selectedDisplayPaths = nextPaths
    }
  }

  private func displayPaths(for item: WorkItem) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for raw in item.workspaces {
      let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !clean.isEmpty else { continue }
      let path = WorkAssociationWorkspace.localURL(clean)?.path ?? clean
      if seen.insert(path).inserted {
        result.append(path)
      }
    }
    return result
  }

  private func matchesDestination(_ item: WorkItem) -> Bool {
    if item.personalState.defersAction { return false }
    switch destination {
    case .needsAttention:
      if let attentionFilter {
        return attentionFilter.includes(item)
      }
      return item.isActionableAttention
    case .running:
      return item.factStatus == .running
    case .project(let id):
      return projectIndex.matches(item, projectID: id)
    case .allSessions:
      return item.source != .bosun
    case .snoozed:
      return false
    }
  }

  private func group(_ filtered: [WorkItem], at now: Date) -> [WorkCenterListGroup] {
    if destination == .needsAttention, let attentionFilter {
      return filtered.isEmpty
        ? []
        : [
          WorkCenterListGroup(
            id: attentionFilter.rawValue, title: attentionFilter.rawValue, items: filtered)
        ]
    }
    if destination == .allSessions {
      return filtered.isEmpty
        ? [] : [WorkCenterListGroup(id: "all-sessions", title: "全部会话", items: filtered)]
    }
    let sorted = sortItems(filtered, at: now)
    switch destination {
    case .needsAttention:
      let urgent = sorted.filter { $0.factStatus == .waiting || $0.factStatus == .blocked }
      let possible = sorted.filter {
        $0.status == .possible && $0.factStatus != .waiting && $0.factStatus != .blocked
      }
      let review = sorted.filter {
        $0.factStatus == .review && $0.status != .possible
      }
      let unread = sorted.filter {
        ($0.factStatus == .unread || $0.hasUnreadResult)
          && $0.factStatus != .waiting && $0.factStatus != .blocked
          && $0.factStatus != .review && $0.status != .possible
      }
      return [
        WorkCenterListGroup(id: "urgent", title: "受阻与等你", items: urgent),
        WorkCenterListGroup(id: "possible", title: "可能需回复", items: possible),
        WorkCenterListGroup(id: "unread", title: "未读结果", items: unread),
        WorkCenterListGroup(id: "review", title: "待验收", items: review),
      ].filter { !$0.items.isEmpty }

    case .running:
      let stalled = sorted.filter { $0.isStalledRunning(at: now) }
      let active = sorted.filter { !$0.isStalledRunning(at: now) }
      return [
        WorkCenterListGroup(id: "stalled", title: "疑似停滞（≥ 5 分钟无更新）", items: stalled),
        WorkCenterListGroup(id: "active", title: "运行中", items: active),
      ].filter { !$0.items.isEmpty }

    case .project:
      let attention = sorted.filter(\.isActionableAttention)
      let running = sorted.filter { !$0.isActionableAttention && $0.factStatus == .running }
      let ended = sorted.filter { !$0.isActionableAttention && $0.factStatus != .running }
      return [
        WorkCenterListGroup(id: "project-attention", title: "需要介入", items: attention),
        WorkCenterListGroup(id: "project-running", title: "运行中", items: running),
        WorkCenterListGroup(id: "project-ended", title: "最近结束", items: ended),
      ].filter { !$0.items.isEmpty }

    case .allSessions, .snoozed:
      return []
    }
  }

  private func sortItems(_ items: [WorkItem], at now: Date) -> [WorkItem] {
    items.enumerated().sorted { left, right in
      let leftRank = priorityRank(left.element, at: now)
      let rightRank = priorityRank(right.element, at: now)
      if leftRank != rightRank { return leftRank < rightRank }
      if destination == .running,
        left.element.isStalledRunning(at: now), right.element.isStalledRunning(at: now),
        left.element.updated != right.element.updated
      {
        return left.element.updated < right.element.updated
      }
      if left.element.updated != right.element.updated {
        return left.element.updated > right.element.updated
      }
      return left.offset < right.offset
    }.map(\.element)
  }

  private func priorityRank(_ item: WorkItem, at now: Date) -> Int {
    if item.factStatus == .waiting || item.factStatus == .blocked { return 0 }
    if item.status == .possible { return 1 }
    if (item.factStatus == .unread || item.hasUnreadResult) && item.factStatus != .review {
      return 2
    }
    if item.factStatus == .review { return 3 }
    if item.factStatus == .running {
      return item.isStalledRunning(at: now) ? 4 : 5
    }
    return 6
  }
}
