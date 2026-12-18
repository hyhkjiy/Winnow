import AppKit
import XCTest

@testable import Winnow

final class WorkHistorySearchTests: XCTestCase {
  @MainActor
  func testHistoryIsSeparateFromQueueAndIdleRefreshNeverScansHistory() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for source in WorkSource.allCases where source != .codex {
      defaults.set(true, forKey: "work.disabled.\(source.rawValue)")
    }
    let session = SearchSession()
    let current = WorkItem(
      source: .codex, id: "current", project: "Project", title: "Archive current",
      status: .waiting, updated: Date())
    let old = WorkItem(
      source: .codex, id: "old", project: "Project", title: "Archive old",
      status: .ended, updated: Date(timeIntervalSince1970: 1), workspaces: ["/repo/Project"])
    session.replaceWork([current])
    var queueChanges = 0
    session.onWorkChanged = { queueChanges += 1 }
    let probe = HistoryProbe()
    let history = WorkHistorySearch(
      session: session, defaults: defaults, debounceNanoseconds: 0,
      load: { source, query in
        await probe.record(source, query.term)
        return WorkHistoryResult(items: [old, old, current], coverage: "本机非归档元数据")
      })
    defer { withExtendedLifetime(history) {} }
    let index = WorkIndex(session: session, defaults: defaults, load: { _, _ in [current] })
    index.refresh()
    session.updateQuery("s ")
    session.updateQuery("")
    try await Task.sleep(nanoseconds: 30_000_000)
    let idleCalls = await probe.calls
    XCTAssertTrue(idleCalls.isEmpty)
    session.updateQuery("s Archive")
    try await eventually { session.historicalWorkItems.count == 2 }
    XCTAssertEqual(session.workItems, [current])
    XCTAssertEqual(queueChanges, 0)
    XCTAssertEqual(session.displayVisibleNodes.compactMap(\.work), [current, old])
    XCTAssertEqual(session.historicalWorkItems.filter { $0.key == old.key }.count, 1)
    XCTAssertTrue(session.historyWarning.isEmpty)
    XCTAssertEqual(session.historyCoverage, "本机非归档元数据")
    let callCount = await probe.calls.count
    index.refresh()
    try await Task.sleep(nanoseconds: 30_000_000)
    let refreshedCallCount = await probe.calls.count
    XCTAssertEqual(refreshedCallCount, callCount)
    session.updateQuery("")
    XCTAssertTrue(session.historicalWorkItems.isEmpty)
    XCTAssertTrue(session.historyWarning.isEmpty)
    XCTAssertEqual(session.workItems, [current])
    XCTAssertTrue(session.displayEntries.isEmpty)
    XCTAssertEqual(session.topLevelWorkCount(), 1)
    XCTAssertEqual(queueChanges, 0)
  }

  @MainActor
  func testLateQueriesSourceDisableAndPanelCloseCannotRestoreStaleResults() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for source in WorkSource.allCases where source != .codex {
      defaults.set(true, forKey: "work.disabled.\(source.rawValue)")
    }
    let session = SearchSession()
    let gate = HistoryGate()
    let history = WorkHistorySearch(
      session: session, defaults: defaults, debounceNanoseconds: 0,
      load: { _, query in await gate.load(query.term) })
    defer { withExtendedLifetime(history) {} }
    session.updateQuery("s old")
    try await eventuallyAsync { await gate.has("old") }
    session.updateQuery("s new")
    try await eventuallyAsync { await gate.has("new") }
    await gate.finish("new")
    try await eventually { session.historicalWorkItems.first?.id == "new" }
    await gate.finish("old")
    try await Task.sleep(nanoseconds: 20_000_000)
    XCTAssertEqual(session.historicalWorkItems.map(\.id), ["new"])

    session.updateQuery("s disabled")
    try await eventuallyAsync { await gate.has("disabled") }
    let index = WorkIndex(session: session, defaults: defaults, load: { _, _ in [] })
    index.toggle(.codex)
    try await eventually {
      session.historicalWorkItems.isEmpty && session.historyWarning == "工作来源均已关闭"
    }
    await gate.finish("disabled")
    try await Task.sleep(nanoseconds: 20_000_000)
    XCTAssertTrue(session.historicalWorkItems.isEmpty)

    index.toggle(.codex)
    try await eventuallyAsync { await gate.has("disabled") }
    await gate.finish("disabled")
    try await eventually { session.historicalWorkItems.first?.id == "disabled" }
    session.updateQuery("s closing")
    try await eventuallyAsync { await gate.has("closing") }
    session.reset()  // OverlayCoordinator.hide clears the same session synchronously.
    await gate.finish("closing")
    try await Task.sleep(nanoseconds: 20_000_000)
    XCTAssertTrue(session.historicalWorkItems.isEmpty)
    XCTAssertTrue(session.historyWarning.isEmpty)
    XCTAssertEqual(session.query, "")
  }

  @MainActor
  func testVisibleCoverageReportsOneFailedSourceWhileOtherHistoryRemainsUsable() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for source in [WorkSource.openCode, .bosun] {
      defaults.set(true, forKey: "work.disabled.\(source.rawValue)")
    }
    let session = SearchSession()
    let history = WorkHistorySearch(
      session: session, defaults: defaults, debounceNanoseconds: 0,
      load: { source, _ in
        if source == .antigravity {
          throw WorkDatabase.Failure(kind: .unsupportedSchema, operation: .prepare)
        }
        return WorkHistoryResult(
          items: [
            WorkItem(
              source: .codex, id: "old", project: "Project",
              title: "Archive", status: .ended, updated: Date(timeIntervalSince1970: 1),
              workspaces: ["/alpha/Project"])
          ], coverage: "Codex：仅本机非归档元数据")
      })
    defer { withExtendedLifetime(history) {} }
    let controller = SearchPanelViewController(session: session, recordSearchHint: { false })
    let panel = SearchPanel(
      contentRect: NSRect(x: 100, y: 100, width: 640, height: 350),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    controller.setPrimary(true)
    panel.orderFront(nil)
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    session.updateQuery("s Archive")
    try await eventually {
      session.historicalWorkItems.count == 1
        && controller.view.subviews.compactMap { $0 as? NSTextField }
          .contains { !$0.isHidden && $0.stringValue.contains("覆盖不完整") }
    }
    XCTAssertTrue(session.historyWarning.contains("Antigravity"))
    XCTAssertEqual(session.selectedNode?.work?.id, "old")
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    var activated = false
    controller.onOpenWork = { activated = $0.id == "old" }
    controller.onSearchWeb = { _ in XCTFail("Explicit work searches stay local") }
    XCTAssertTrue(
      controller.control(
        search, textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertTrue(activated)
  }

  func testOnlyExplicitMetadataSearchesExpandHistoryAndPrefixesOverrideStoredScope() throws {
    for query in ["", "  ", "s ", "t ", "p ", "w old", "tb old", "bm old", "@", "@next old", "@wait old"] {
      XCTAssertNil(WorkHistoryQuery(query, scope: .all), query)
    }
    for scope in [SearchScope.windows, .tabs, .sites] {
      XCTAssertNil(WorkHistoryQuery("old", scope: scope))
    }
    let sessionSources = WorkSource.allCases.filter { $0 != .bosun }
    for (text, scope, sources) in [
      ("old", SearchScope.all, WorkSource.allCases),
      ("old", .sessions, sessionSources),
      ("old", .tasks, [.bosun]),
      ("s old", .tasks, sessionSources),
      ("t old", .sites, [.bosun]),
      ("p old", .sites, WorkSource.allCases),
    ] {
      let query = try XCTUnwrap(WorkHistoryQuery(text, scope: scope))
      XCTAssertEqual(query.sources(scope: scope, query: text), sources, text)
    }
  }

  @MainActor
  private func eventually(_ predicate: () -> Bool) async throws {
    for _ in 0..<100 {
      if predicate() { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail("History did not reach expected state")
  }

  private func eventuallyAsync(_ predicate: () async -> Bool) async throws {
    for _ in 0..<100 {
      if await predicate() { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail("History request did not start")
  }
}

private actor HistoryProbe {
  var calls: [String] = []
  func record(_ source: WorkSource, _ term: String) { calls.append("\(source.rawValue)/\(term)") }
}

private actor HistoryGate {
  private var pending: [String: CheckedContinuation<WorkHistoryResult, Never>] = [:]
  func load(_ term: String) async -> WorkHistoryResult {
    await withCheckedContinuation { pending[term] = $0 }
  }
  func has(_ term: String) -> Bool { pending[term] != nil }
  func finish(_ term: String) {
    pending.removeValue(forKey: term)?.resume(
      returning: WorkHistoryResult(
        items: [
          WorkItem(
            source: .codex, id: term, project: "Project", title: term, status: .ended,
            updated: Date(timeIntervalSince1970: 1))
        ], coverage: "Codex 元数据"))
  }
}
