import AppKit
import XCTest

@testable import Winnow

final class WorkSearchTests: XCTestCase {
  @MainActor
  func testHomeScopesAndSafeActivation() throws {
    let session = SearchSession()
    let date = Date()
    let waiting = WorkItem(
      source: .codex, id: "same", project: "alpha", title: "Choose", status: .possible,
      updated: date)
    let review = WorkItem(
      source: .bosun, id: "same", project: "alpha", title: "Review", status: .review,
      updated: date)
    let running = WorkItem(
      source: .openCode, id: "beta", project: "beta", title: "Build", status: .running,
      updated: date)
    session.replaceWork([running, waiting, review])
    XCTAssertEqual(session.contentState, .idle)
    XCTAssertTrue(session.displayEntries.isEmpty)
    XCTAssertNil(session.selectedNode)
    XCTAssertEqual(session.topLevelWorkCount(), 2)
    XCTAssertEqual(session.topLevelFacetCounts()[.all], 0)
    for (query, expected) in [
      ("s codex alpha", [waiting]), ("@wait alpha", [waiting]), ("@run", [running]),
      ("t alpha", [review]), ("@review", [review]), ("@error", []), ("w alpha", []),
      ("bm alpha", []), ("p alpha", [waiting, review]), ("@", [waiting, review, running]),
    ] {
      session.updateQuery(query)
      XCTAssertEqual(session.displayVisibleNodes.compactMap(\.work), expected, query)
    }
    session.selectNode(id: .work(review.key))
    session.replaceWork([review, waiting])
    XCTAssertEqual(session.selectedNode?.work, review)
    session.reset()
    XCTAssertEqual(session.workItems.count, 2)
    session.setScope(.sites)
    XCTAssertTrue(session.displayVisibleNodes.compactMap(\.work).isEmpty)
  }

  @MainActor
  func testWorkReturnDoesNotLaunchWebSearch() throws {
    let session = SearchSession()
    let controller = SearchPanelViewController(session: session)
    controller.loadViewIfNeeded()
    controller.setPrimary(true)
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    var opened: WorkItem?
    controller.onOpenWork = { opened = $0 }
    controller.onSearchWeb = { _ in XCTFail("Work queries must stay local") }
    let item = WorkItem(
      source: .antigravity, id: "abc", project: "demo", title: "Test", status: .unknown,
      updated: Date())
    session.replaceWork([item])
    for query in ["s private.example", "@wait", "p private", "t private", "@error demo", "s demo"] {
      session.updateQuery(query)
      XCTAssertTrue(
        controller.control(
          search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
      XCTAssertEqual(opened, query == "s demo" ? item : nil)
    }
  }

  @MainActor
  func testOptInClassificationAndFailureIsolation() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let session = SearchSession()
    let date = Date()
    var calls = 0
    let index = WorkIndex(
      session: session, defaults: defaults,
      load: { source, includeReplies in
        if source == .bosun { throw CocoaError(.fileReadUnknown) }
        return [
          WorkItem(
            source: source, id: "one", project: "demo", title: "Test",
            status: source == .codex ? .ended : .unknown, updated: date,
            reply: includeReplies ? "请确认" : nil)
        ]
      },
      classify: { _ in
        calls += 1
        return true
      })
    let sessionSourcesCount = WorkSource.allCases.filter { $0 != .bosun }.count
    index.refresh()
    try await eventually {
      session.workItems.count == sessionSourcesCount && session.workWarning.contains("Bosun")
    }
    XCTAssertEqual(calls, 0)
    index.toggle(nil)
    try await eventually { session.workItems.first?.status == .possible }
    XCTAssertEqual(calls, 1)
    XCTAssertTrue(session.workItems.allSatisfy { $0.reply == nil })
    index.toggle(.codex)
    try await eventually { session.workItems.count == sessionSourcesCount - 1 }
    XCTAssertFalse(session.workItems.contains { $0.source == .codex })
  }

  @MainActor
  func testOfflineScorerPreservesUnreadRowAndShowsWarning() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let session = SearchSession()
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    defer { panel.contentViewController = nil }
    controller.setPrimary(true)
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    let index = WorkIndex(
      session: session, defaults: defaults,
      load: { source, _ in
        guard source == .codex else { return [] }
        return [
          WorkItem(
            source: source, id: "abc", project: "demo", title: "Check inbox",
            status: .unread, updated: Date(), reply: "请确认")
        ]
      },
      classify: { _ in throw ReplyClassifier.ClassificationError.localModelMissing })
    index.toggle(nil)
    try await eventually {
      session.topLevelWorkCount() == 1 && session.workWarning.contains("回复推断")
        && session.workWarning.contains("未下载本地模型")
    }
    XCTAssertTrue(session.workAlert.isEmpty)
    XCTAssertFalse(
      WorkMenuSummary(items: session.workItems, warning: session.workAlert).badge.contains("⚠"))
    session.updateQuery("@next")
    try await eventually { outline.numberOfRows == 2 }
    let node = try XCTUnwrap(session.selectedNode)
    XCTAssertEqual(node.work?.status, .unread)
    XCTAssertNil(node.work?.reply)
    let row = outline.row(forItem: node)
    let cell = try XCTUnwrap(
      outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)
    XCTAssertEqual(cell.textField?.stringValue, "Check inbox")
    XCTAssertEqual(cell.textField?.accessibilityLabel(), "未读 · Check inbox")
  }

  func testWorkQueryOrdersReviewAfterUnreadAndBeforeRunningAndEnded() {
    let now = Date()
    let blocked = WorkItem(
      source: .openCode, id: "b", project: "p", title: "Blocked", status: .blocked, updated: now)
    let unread = WorkItem(
      source: .antigravity, id: "u", project: "p", title: "Unread", status: .unread, updated: now)
    let review = WorkItem(
      source: .bosun, id: "r", project: "p", title: "Review", status: .review, updated: now)
    let running = WorkItem(
      source: .codex, id: "run", project: "p", title: "Running", status: .running, updated: now)
    let ended = WorkItem(
      source: .antigravity, id: "e", project: "p", title: "Ended", status: .ended, updated: now)

    let withRunning = WorkQuery("").sections(
      items: [ended, running, review, unread, blocked], showsAllWhenEmpty: true)
    XCTAssertEqual(
      withRunning.map(\.displayTitle),
      ["需干预 · 1", "未读 · 1", "待验收 · 1", "运行中 · 1", "已结束 · 1"])

    let withoutRunning = WorkQuery("").sections(
      items: [ended, review, unread, blocked], showsAllWhenEmpty: true)
    XCTAssertEqual(
      withoutRunning.map(\.displayTitle),
      ["需干预 · 1", "未读 · 1", "待验收 · 1", "已结束 · 1"])
  }

  @MainActor
  private func eventually(_ match: () -> Bool) async throws {
    for _ in 0..<100 {
      if match() { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail("Index did not publish expected results")
  }
}
