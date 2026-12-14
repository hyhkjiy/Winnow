import Combine
import Foundation

enum WorkCenterSection: String, CaseIterable {
  case attention = "待我处理"
  case possible = "可能需回复"
  case review = "待验收"
  case unread = "未读结果"
  case running = "运行中"
  case sessions = "全部会话"

  func includes(_ item: WorkItem) -> Bool {
    switch self {
    case .attention: item.factStatus == .waiting || item.factStatus == .blocked
    case .possible: item.status == .possible
    case .review: item.factStatus == .review
    case .unread: item.factStatus == .unread || item.hasUnreadResult
    case .running: item.factStatus == .running
    case .sessions: item.source != .bosun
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
  private var snapshot: [WorkItem] = []

  var projects: [String] {
    var names = Set(snapshot.map(\.project))
    if let project { names.insert(project) }
    return names.filter { !$0.isEmpty }.sorted()
  }

  var selected: WorkItem? { items.first { $0.key == selection } }

  func replace(_ updated: [WorkItem], warning: String, disabled: [WorkSource]) {
    snapshot = WorkItem.unique(updated)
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
