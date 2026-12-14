import AppKit
import XCTest

@testable import Winnow

@MainActor
final class WorkCenterTests: XCTestCase {
  private func item(
    _ id: String, _ status: WorkStatus, source: WorkSource = .codex,
    project: String = "A", age: TimeInterval = 0
  ) -> WorkItem {
    WorkItem(
      source: source, id: id, project: project, title: "测试 \(id)", status: status,
      updated: Date().addingTimeInterval(-age))
  }

  func testViewsAndCombinedFilters() async {
    let model = WorkCenterModel()
    var possible = item("u", .possible)
    possible.observedStatus = .unread
    model.replace(
      [
        item("a", .waiting), item("b", .blocked, source: .bosun), possible,
        item("r", .review, source: .bosun), item("run", .running, project: "B"),
        item("old", .ended, age: 90000), item("x", .unknown, source: .openCode),
      ],
      warning: "OpenCode 部分不可用", disabled: [.antigravity])
    let expected: [WorkCenterSection: [String]] = [
      .attention: ["a", "b"], .possible: ["u"],
      .review: ["r"], .unread: ["u"], .running: ["run"], .sessions: ["a", "u", "run", "old", "x"],
    ]
    for (section, ids) in expected {
      model.section = section
      XCTAssertEqual(model.items.map(\.id), ids)
    }
    model.section = .sessions
    model.source = .codex
    model.project = "A"
    model.period = .day
    XCTAssertEqual(model.items.map(\.id), ["a", "u"])
    model.query = "U"
    XCTAssertEqual(model.selected?.factStatus, .unread)
    model.query = "empty"
    XCTAssertNil(model.selected)
    XCTAssertTrue(model.coverage.contains("OpenCode"))
    XCTAssertTrue(model.coverage.contains("Antigravity"))
  }

  func testSelectionUsesIdentityThenSurvivingNeighbor() async {
    let model = WorkCenterModel()
    let rows = ["a", "b", "c", "d"].map { item($0, .waiting) }
    model.replace(Array(rows.prefix(3)), warning: "", disabled: [])
    model.selection = rows[1].key
    model.replace([rows[3], rows[2], rows[1], rows[0]], warning: "", disabled: [])
    XCTAssertEqual(model.selected?.id, "b")
    model.replace([rows[2], rows[0]], warning: "", disabled: [])
    XCTAssertEqual(model.selected?.id, "a")
    model.replace([], warning: "", disabled: [])
    XCTAssertNil(model.selection)
  }

  func testWindowKeepsStateAndRecoversFromOffscreenFrame() async throws {
    _ = NSApplication.shared
    let center = WorkCenterWindowController { _ in XCTFail("仅选择不应跳转") }
    let window = try XCTUnwrap(center.window)
    defer { window.close() }
    center.model.replace([item("a", .waiting)], warning: "", disabled: [])
    center.model.query = "a"
    window.setFrameOrigin(NSPoint(x: 50000, y: 50000))
    NotificationCenter.default.post(
      name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
    XCTAssertTrue(NSScreen.screens.contains { $0.visibleFrame.intersects(window.frame) })
    for width in [480.0, 1080.0] {
      window.setContentSize(NSSize(width: width, height: 550))
      window.contentView?.layoutSubtreeIfNeeded()
      XCTAssertEqual(center.model.selected?.id, "a")
      XCTAssertEqual(center.model.query, "a")
    }
  }
}
