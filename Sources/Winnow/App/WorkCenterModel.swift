import Combine
import Foundation

enum WorkCenterSection: String, CaseIterable {
  case attention = "待我处理"
  case possible = "可能需回复"
  case review = "待验收"
  case unread = "未读结果"
  case running = "运行中"
  case sessions = "全部会话"
  case snoozed = "稍后处理"

  func includes(_ item: WorkItem) -> Bool {
    if item.personalState.defersAction { return self == .snoozed }
    return switch self {
    case .attention: item.factStatus == .waiting || item.factStatus == .blocked
    case .possible: item.status == .possible
    case .review: item.factStatus == .review
    case .unread: item.factStatus == .unread || item.hasUnreadResult
    case .running: item.factStatus == .running
    case .sessions: item.source != .bosun
    case .snoozed: false
    }
  }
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
  @Published var section = WorkCenterSection.attention { didSet { filter() } }
  @Published var project: String? { didSet { filter() } }
  @Published var source: WorkSource? { didSet { filter() } }
  @Published var period = WorkPeriod.all { didSet { filter() } }
  @Published var query = "" { didSet { filter() } }
  @Published var selection: String?
  @Published private(set) var items: [WorkItem] = []
  @Published private(set) var coverage = ""
  @Published private(set) var deferred: [WorkPersonalRecord] = []
  @Published private(set) var actionMessage = ""
  private weak var index: WorkIndex?

  var supportsPersonalActions: Bool { index != nil }
  var selectedDeferred: WorkPersonalRecord? { deferred.first { $0.id == selection } }
  var displayedCount: Int { section == .snoozed ? deferred.count : items.count }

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
      actionMessage = "个人状态入口尚未连接，请重新打开工作中心。"
      return
    }
    do {
      try action()
      actionMessage = ""
      refreshPersonalState()
    } catch { actionMessage = error.localizedDescription }
  }

  private func refreshPersonalState() {
    if let index { snapshot = index.allItems }
    filter()
  }
  private var snapshot: [WorkItem] = []

  var projects: [String] {
    var names = Set(snapshot.map(\.project))
    if let project { names.insert(project) }
    return names.filter { !$0.isEmpty }.sorted()
  }

  var selected: WorkItem? { items.first { $0.key == selection } }

  func replace(_ updated: [WorkItem], warning: String, disabled: [WorkSource]) {
    snapshot = WorkItem.unique(index?.allItems ?? updated)
    var messages = ["每个会话来源最多 30 条近期记录 · Bosun 仅含关注事项"]
    if !disabled.isEmpty {
      messages.append("已关闭 · " + disabled.map(\.rawValue).joined(separator: "、"))
    }
    if !warning.isEmpty { messages.append(warning) }
    coverage = messages.joined(separator: "\n")
    filter()
  }

  func focus(_ target: WorkCenterSection, selecting key: String? = nil) {
    query = ""
    project = nil
    source = nil
    period = .all
    section = target
    if let key, items.contains(where: { $0.key == key }) { selection = key }
  }

  private func filter() {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let cutoff = period.cutoff
    if section == .snoozed {
      deferred = (index?.deferredRequests ?? []).filter { record in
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
      items = []
      if !deferred.contains(where: { $0.id == selection }) { selection = deferred.first?.id }
      return
    }
    deferred = []
    let filtered = snapshot.filter { item in
      section.includes(item) && (project == nil || project == item.project)
        && (source == nil || source == item.source) && item.updated >= cutoff
        && (term.isEmpty
          || [item.title, item.project, item.id].contains {
            $0.localizedCaseInsensitiveContains(term)
          })
    }
    let keys = Set(filtered.map(\.key))
    var next = selection
    if let selection, !keys.contains(selection),
      let index = items.firstIndex(where: { $0.key == selection })
    {
      next =
        items.dropFirst(index + 1).first { keys.contains($0.key) }?.key
        ?? items.prefix(index).last { keys.contains($0.key) }?.key
    }
    items = filtered
    if next.map(keys.contains) != true { next = filtered.first?.key }
    if selection != next { selection = next }
  }
}
