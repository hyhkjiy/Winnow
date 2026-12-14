import XCTest

@testable import Winnow

@MainActor
final class WorkMenuSummaryTests: XCTestCase {
  func testCountsMatchCenterAfterRepeatedEventsAndFilterReset() async {
    var rows = [WorkStatus.waiting, .waiting, .blocked, .possible, .review, .unread, .running]
      .enumerated().map { index, status in
        WorkItem(
          source: .codex, id: String(index), project: "A", title: "Test", status: status,
          updated: Date())
      }
    rows[2].hasUnreadResult = true
    rows.append(rows[0])
    let model = WorkCenterModel()
    model.replace(rows, warning: "", disabled: [])
    let summary = WorkMenuSummary(items: rows, warning: "")
    XCTAssertEqual(summary.badge, "3")
    let ids: [WorkCenterSection: [String]] = [
      .attention: ["0", "1", "2"], .unread: ["2", "5"],
      .possible: ["3"], .review: ["4"], .running: ["6"],
    ]
    for section in WorkMenuSummary.sections {
      model.query = "unmatched"
      model.source = .bosun
      model.focus(section)
      XCTAssertEqual(model.items.map(\.id), ids[section])
      XCTAssertEqual(model.items.count, summary.count(section))
    }
    XCTAssertEqual(WorkMenuSummary(items: rows.filter { $0.id != "0" }, warning: "").badge, "2")
    XCTAssertEqual(WorkMenuSummary(items: [], warning: "").badge, "")
    XCTAssertTrue(WorkMenuSummary(items: [], warning: "Codex").badge.contains("⚠"))
  }
}
