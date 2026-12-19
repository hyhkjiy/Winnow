import Foundation

extension WorkItem {
  static func unique(_ items: [WorkItem]) -> [WorkItem] {
    var seen = Set<String>()
    return items.filter { seen.insert($0.key).inserted }
  }
}

struct WorkMenuSummary {
  static let sections: [WorkCenterSection] = [.attention, .possible, .unread, .review, .running]
  let warning: String
  private let counts: [WorkCenterSection: Int]

  init(items: [WorkItem], warning: String) {
    self.warning = warning
    let unique = WorkItem.unique(items)
    counts = Dictionary(
      uniqueKeysWithValues: Self.sections.map { section in
        (section, unique.filter(section.includes).count)
      })
  }

  func count(_ section: WorkCenterSection) -> Int { counts[section, default: 0] }

  var badge: String {
    let requests = count(.attention)
    return (requests == 0 ? "" : String(requests)) + (warning.isEmpty ? "" : " ⚠")
  }
}
