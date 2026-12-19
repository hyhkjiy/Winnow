import Foundation

struct WorkQuery {
  private let prefix: String
  let term: String
  var prefixToken: String { prefix }
  var isScoped: Bool { !prefix.isEmpty }
  var scope: SearchScope? {
    switch prefix {
    case "s": .sessions
    case "t": .tasks
    default: nil
    }
  }
  var label: String? {
    switch prefix {
    case "wk": "工作动态"
    case "s": "会话"
    case "t": "任务"
    case "p": "项目"
    case "@": "工作动态"
    case "@wait": "等待回复"
    case "@run": "运行中"
    case "@error": "需干预"
    case "@review": "待验收"
    case "@next": "待处理"
    default: nil
    }
  }

  init(_ query: String) {
    let first = query.prefix { !$0.isWhitespace }.lowercased()
    let scope =
      (["wk", "s", "t", "p"].contains(first) && query.count > first.count)
      || ["@", "@wait", "@run", "@error", "@review", "@next"].contains(first)
    prefix = scope ? first : ""
    term = query.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func matches(_ item: WorkItem) -> Bool {
    switch prefix {
    case "s" where item.source == .bosun: return false
    case "t" where item.source != .bosun: return false
    case "@wait" where item.status != .waiting && item.status != .possible: return false
    case "@run" where item.status != .running: return false
    case "@error" where item.status != .blocked: return false
    case "@review" where item.status != .review: return false
    case "@next" where !item.status.needsAttention && item.status != .unread: return false
    default: break
    }
    let text =
      prefix == "p"
      ? ([item.project] + item.workspaces).joined(separator: " ")
      : "\(item.project) \(item.workspaces.joined(separator: " ")) \(item.source.rawValue) \(item.title) \(item.id)"
    return term.split(whereSeparator: \.isWhitespace).allSatisfy {
      text.localizedCaseInsensitiveContains(String($0))
    }
  }

  func matchingItems(
    in items: [WorkItem],
    scope: SearchScope = .all,
    filter: WorkScopeFilter = .all,
    showsAllWhenEmpty: Bool = false
  ) -> [WorkItem] {
    let scoped = items.filter { item in
      let matchesScope =
        switch scope {
        case .sessions: item.source != .bosun
        case .tasks: item.source == .bosun
        case .all: true
        default: false
        }
      guard matchesScope else { return false }
      guard !isScoped else { return true }
      switch filter {
      case .all: return true
      case .next: return item.status.needsAttention || item.status == .unread
      case .waiting: return item.status == .waiting || item.status == .possible
      case .review: return item.status == .review
      case .sessions: return item.source != .bosun
      case .tasks: return item.source == .bosun
      }
    }
    let home = !showsAllWhenEmpty && scope == .all && !isScoped && filter == .all && term.isEmpty
    return home
      ? scoped.filter { $0.status.needsAttention || $0.status == .unread }
      : scoped.filter(self.matches)
  }

  func sections(
    items: [WorkItem],
    scope: SearchScope = .all,
    filter: WorkScopeFilter = .all,
    showsAllWhenEmpty: Bool = false
  ) -> [WindowSearchNode] {
    let home = !showsAllWhenEmpty && scope == .all && !isScoped && filter == .all && term.isEmpty
    let matches = matchingItems(
      in: items, scope: scope, filter: filter, showsAllWhenEmpty: showsAllWhenEmpty)
    let groups = Dictionary(grouping: matches, by: \.status)
    return WorkStatus.allCases.compactMap { status in
      guard let group = groups[status] else { return nil }
      let rows = group.prefix(home ? 3 : group.count).map { item in
        WindowSearchNode(
          id: .work(item.key), kind: .work, displayTitle: item.title, work: item)
      }
      let hint = rows.count < group.count ? " · @next 查看全部" : ""
      return WindowSearchNode(
        id: .section("work-\(status.rawValue)"), kind: .section,
        displayTitle: "\(status.label) · \(group.count)\(hint)", children: rows)
    }
  }
}
