import AppKit
import XCTest

@testable import Winnow

@MainActor
final class WorkPersonalStateTests: XCTestCase {
  private final class Clock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
  }

  private final class Source: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [WorkItem]
    private var offline = false
    private(set) var reads = 0

    init(_ items: [WorkItem]) { self.items = items }

    func replace(_ items: [WorkItem], offline: Bool = false) {
      lock.lock()
      defer { lock.unlock() }
      self.items = items
      self.offline = offline
    }

    func load(_ source: WorkSource) throws -> [WorkItem] {
      guard source == .codex else { return [] }
      lock.lock()
      defer { lock.unlock() }
      reads += 1
      if offline { throw CocoaError(.fileReadUnknown) }
      return items
    }
  }

  private func item(_ request: String?, status: WorkStatus = .waiting, id: String = "session")
    -> WorkItem
  {
    WorkItem(
      source: .codex, id: id, project: "project", title: "private title",
      status: status, updated: Date(), reply: "private body", requestID: request)
  }

  private func index(
    _ source: Source, store: WorkPersonalStore, clock: Clock,
    session: SearchSession? = nil, schedules: Bool = false
  ) -> WorkIndex {
    WorkIndex(
      session: session ?? SearchSession(), load: { sourceKind, _ in try source.load(sourceKind) },
      personalStore: store, now: { clock.date }, schedulesPersonalRefresh: schedules)
  }

  private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("等待来源核实或状态发布超时")
  }

  func testViewedPreservesFactAndSnoozeSurvivesRestartWithoutContent() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let file = home.appendingPathComponent("personal.json")
    let clock = Clock()
    let a = item("A")
    let other = item("other", id: "other-session")
    let source = Source([a, other])
    let store = try WorkPersonalStore(fileURL: file)
    let session = SearchSession()
    let first = index(source, store: store, clock: clock, session: session)
    first.refresh()
    try await eventually { first.allItems.count == 2 }
    try first.markViewed(a)
    XCTAssertEqual(first.allItems.first { $0.id == a.id }?.factStatus, .waiting)
    XCTAssertEqual(first.availableItems.count, 2)
    try first.snooze(a, until: clock.date.addingTimeInterval(3600))
    XCTAssertEqual(first.availableItems.map(\.id), [other.id])
    XCTAssertEqual(session.workItems.map(\.id), [other.id])
    XCTAssertEqual(first.allItems.count, 2)
    let bytes = try Data(contentsOf: file)
    let text = String(decoding: bytes, as: UTF8.self)
    XCTAssertFalse(text.contains("private title"))
    XCTAssertFalse(text.contains("private body"))
    XCTAssertFalse(text.contains("reply"))
    XCTAssertFalse(text.contains("url"))
    let restarted = index(source, store: try WorkPersonalStore(fileURL: file), clock: clock)
    restarted.refresh()
    try await eventually { restarted.allItems.count == 2 }
    XCTAssertEqual(restarted.availableItems.map(\.id), [other.id])
    XCTAssertEqual(restarted.deferredRequests.count, 1)
    let model = WorkCenterModel()
    model.bind(to: restarted)
    model.replace(restarted.allItems, warning: "", disabled: [])
    model.section = .attention
    XCTAssertEqual(model.items.map(\.id), [other.id])
    model.section = .snoozed
    XCTAssertEqual(model.deferred.map(\.identity.requestID), ["A"])
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }

  func testDueRevalidationRestoresOnceAndUpdatesSharedViewsAndSummary() async throws {
    let clock = Clock()
    let a = item("A")
    let source = Source([a, a])
    let store = try WorkPersonalStore()
    let session = SearchSession()
    let index = index(source, store: store, clock: clock, session: session)
    let model = WorkCenterModel()
    model.bind(to: index)
    session.onWorkChanged = { [weak model, weak index] in
      guard let model, let index else { return }
      model.replace(index.allItems, warning: session.workWarning, disabled: [])
    }
    index.refresh()
    try await eventually { index.availableItems.count == 1 }
    try index.snooze(a, until: clock.date.addingTimeInterval(60))
    XCTAssertEqual(WorkMenuSummary(items: index.availableItems, warning: "").count(.attention), 0)
    XCTAssertTrue(model.items.isEmpty)
    clock.date += 61
    index.recheckDeferred()
    XCTAssertTrue(index.availableItems.isEmpty)
    try await eventually { index.availableItems.count == 1 }
    let restored = try XCTUnwrap(store.records[a.requestKey!])
    XCTAssertEqual(restored.resolution, .restored)
    XCTAssertEqual(model.items.map(\.requestKey), [a.requestKey])
    XCTAssertEqual(WorkMenuSummary(items: index.availableItems, warning: "").count(.attention), 1)
    clock.date += 60
    index.refresh()
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(store.records[a.requestKey!]?.changedAt, restored.changedAt)
    XCTAssertEqual(index.availableItems.count, 1)
  }

  func testDeferredRecordChangesRefreshCenterWhenAvailableItemsStayEmpty() async throws {
    let clock = Clock()
    let a = item("A")
    let source = Source([a])
    let store = try WorkPersonalStore()
    let session = SearchSession()
    let index = index(source, store: store, clock: clock, session: session)
    let model = WorkCenterModel()
    model.bind(to: index)
    model.section = .snoozed
    var notifications = 0
    session.onWorkChanged = {
      notifications += 1
      model.replace(index.allItems, warning: session.workWarning, disabled: [])
    }
    index.refresh()
    try await eventually { index.allItems.count == 1 }
    try index.snooze(a, until: clock.date.addingTimeInterval(10))
    let beforeChange = notifications
    try index.snooze(a, until: clock.date.addingTimeInterval(20))
    XCTAssertTrue(session.workItems.isEmpty)
    XCTAssertEqual(notifications, beforeChange + 1)
    XCTAssertEqual(model.deferred.first?.snoozedUntil, clock.date.addingTimeInterval(20))
    try index.restore(a)
    XCTAssertEqual(model.deferred.first?.resolution, .pendingVerification)
    try await eventually { index.availableItems.count == 1 }
    try index.snooze(a, until: clock.date.addingTimeInterval(10))
    source.replace([])
    index.refresh()
    try await eventually { index.allItems.isEmpty }
    let beforeExpiry = notifications
    clock.date += 11
    index.recheckDeferred()
    XCTAssertTrue(session.workItems.isEmpty)
    XCTAssertTrue(session.workAlert.isEmpty)
    XCTAssertEqual(notifications, beforeExpiry + 1)
    XCTAssertEqual(model.deferred.first?.resolution, .pendingVerification)
    XCTAssertEqual(
      model.deferred.first?.state(at: clock.date), .pendingVerification(since: clock.date))
  }

  func testEarlyRestoreRechecksSourceBeforeReturningRequest() async throws {
    let clock = Clock()
    let a = item("A")
    let source = Source([a])
    let store = try WorkPersonalStore()
    let index = index(source, store: store, clock: clock)
    index.refresh()
    try await eventually { index.allItems.count == 1 }
    try index.snooze(a, until: clock.date.addingTimeInterval(3600))
    try index.restore(a)
    XCTAssertTrue(index.availableItems.isEmpty)
    try await eventually { index.availableItems.count == 1 }
    XCTAssertEqual(store.records[a.requestKey!]?.resolution, .restored)
  }

  func testOfflineOrMissingDueRequestRemainsPendingWithoutFakeItems() async throws {
    let clock = Clock()
    let a = item("A")
    let source = Source([a])
    let store = try WorkPersonalStore()
    let session = SearchSession()
    let index = index(source, store: store, clock: clock, session: session)
    index.refresh()
    try await eventually { index.allItems.count == 1 }
    try index.snooze(a, until: clock.date.addingTimeInterval(10))
    source.replace([], offline: true)
    clock.date += 11
    index.recheckDeferred()
    try await eventually { session.workWarning.contains("Codex") }
    XCTAssertTrue(index.allItems.isEmpty)
    XCTAssertTrue(index.availableItems.isEmpty)
    XCTAssertEqual(index.deferredRequests.count, 1)
    XCTAssertEqual(store.records[a.requestKey!]?.resolution, .pendingVerification)
    let model = WorkCenterModel()
    model.bind(to: index)
    model.section = .snoozed
    XCTAssertEqual(model.deferred.count, 1)
    XCTAssertNil(model.item(for: model.deferred[0]))
    source.replace([])
    index.refresh()
    try await eventually { session.workWarning.isEmpty }
    XCTAssertEqual(store.records[a.requestKey!]?.resolution, .pendingVerification)
    XCTAssertTrue(index.availableItems.isEmpty)
    source.replace([a])
    index.refresh()
    try await eventually { index.availableItems.count == 1 }
  }

  func testResolvedRequestDoesNotReturnAndNewRequestBypassesOldSnooze() async throws {
    let clock = Clock()
    let a = item("A")
    let source = Source([a])
    let store = try WorkPersonalStore()
    let index = index(source, store: store, clock: clock)
    index.refresh()
    try await eventually { index.allItems.count == 1 }
    try index.snooze(a, until: clock.date.addingTimeInterval(10))
    source.replace([item("A", status: .ended)])
    clock.date += 11
    index.recheckDeferred()
    try await eventually { store.records[a.requestKey!]?.resolution == .resolved }
    XCTAssertFalse(index.availableItems.contains { $0.needsPersonalAttention })
    let b = item("B")
    source.replace([b])
    index.refresh()
    try await eventually { index.availableItems.first?.requestKey == b.requestKey }
    try index.snooze(b, until: clock.date.addingTimeInterval(3600))
    var renamed = b
    // WorkItem.title is immutable; reconstruct with same source request, different title and time.
    renamed = WorkItem(
      source: b.source, id: b.id, project: b.project, title: "renamed",
      status: .waiting, updated: b.updated.addingTimeInterval(300), requestID: b.requestID)
    source.replace([renamed])
    index.refresh()
    try await eventually { index.allItems.first?.title == "renamed" }
    XCTAssertTrue(index.availableItems.isEmpty)
    let c = item("C")
    source.replace([c])
    index.refresh()
    try await eventually { index.availableItems.first?.requestKey == c.requestKey }
    XCTAssertEqual(store.records[b.requestKey!]?.resolution, .superseded)
    XCTAssertThrowsError(try index.snooze(b, until: clock.date.addingTimeInterval(30)))
    XCTAssertEqual(index.availableItems.first?.requestKey, c.requestKey)
  }

  func testWakeAfterDeadlineUsesSameRevalidationPath() async throws {
    let clock = Clock()
    let a = item("A")
    let source = Source([a])
    let store = try WorkPersonalStore()
    let index = index(source, store: store, clock: clock, schedules: true)
    index.refresh()
    try await eventually { index.allItems.count == 1 }
    try index.snooze(a, until: clock.date.addingTimeInterval(3600))
    clock.date += 7200
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
    try await eventually { store.records[a.requestKey!]?.resolution == .restored }
    XCTAssertEqual(index.availableItems.count, 1)
  }

  func testUnknownIdentityAndFailedPersistenceDoNotHideRequest() async throws {
    let clock = Clock()
    let a = item(nil)
    let source = Source([a])
    let index = index(source, store: try WorkPersonalStore(), clock: clock)
    index.refresh()
    try await eventually { index.allItems.count == 1 }
    XCTAssertThrowsError(try index.markViewed(a))
    XCTAssertThrowsError(try index.snooze(a, until: clock.date.addingTimeInterval(60)))
    XCTAssertEqual(index.availableItems.count, 1)
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let store = try WorkPersonalStore(fileURL: path)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    let b = item("B")
    source.replace([b])
    let failing = self.index(source, store: store, clock: clock)
    failing.refresh()
    try await eventually { failing.allItems.count == 1 }
    XCTAssertThrowsError(try failing.snooze(b, until: clock.date.addingTimeInterval(60)))
    XCTAssertTrue(store.records.isEmpty)
    XCTAssertEqual(failing.availableItems.count, 1)
    XCTAssertEqual(failing.allItems[0].factStatus, .waiting)
  }

  func testNativeWindowPersonalActionsAt460AndWide() async throws {
    guard let output = ProcessInfo.processInfo.environment["WINNOW_PERSONAL_UI_SNAPSHOTS"]
    else { throw XCTSkip("仅在原生窗口截图核验时运行") }
    _ = NSApplication.shared
    let clock = Clock()
    let a = item("A")
    let source = Source([a])
    let store = try WorkPersonalStore()
    let session = SearchSession()
    let index = index(source, store: store, clock: clock, session: session)
    let center = WorkCenterWindowController { _ in XCTFail("个人处置不应导航到来源") }
    let window = try XCTUnwrap(center.window)
    defer { window.close() }
    center.model.bind(to: index)
    session.onWorkChanged = { [weak center, weak index] in
      guard let center, let index else { return }
      center.model.replace(index.allItems, warning: "", disabled: [])
    }
    index.refresh()
    try await eventually { center.model.items.count == 1 }
    let directory = URL(fileURLWithPath: output)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    func capture(_ name: String) throws {
      let view = try XCTUnwrap(window.contentView)
      view.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      try data.write(to: directory.appendingPathComponent(name + ".png"))
    }
    window.setContentSize(NSSize(width: 460, height: 420))
    window.orderFront(nil)
    try await Task.sleep(for: .milliseconds(150))
    try capture("460-list")
    center.model.selection = nil
    try await Task.sleep(for: .milliseconds(30))
    center.model.selection = a.key
    try await Task.sleep(for: .milliseconds(250))
    try capture("460-detail")
    center.model.markViewed(a)
    XCTAssertEqual(center.model.selected?.factStatus, .waiting)
    window.setContentSize(NSSize(width: 1100, height: 680))
    try await Task.sleep(for: .milliseconds(100))
    try capture("wide-viewed")
    center.model.snooze(a, until: clock.date.addingTimeInterval(3600))
    center.model.section = .snoozed
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(center.model.deferred.count, 1)
    try capture("wide-snoozed")
    let record = try XCTUnwrap(center.model.selectedDeferred)
    center.model.restore(record)
    try await eventually { index.availableItems.count == 1 }
    XCTAssertEqual(center.model.displayedCount, 0)
    XCTAssertTrue(window.isVisible)
  }

  func testIdentitiesDoNotCollideAcrossSourcesOrWorkspaces() throws {
    let a = item("A")
    var b = a
    b.workspaceKey = "other"
    let c = WorkItem(
      source: .openCode, id: a.id, project: a.project, title: a.title,
      status: a.status, updated: a.updated, requestID: "A")
    XCTAssertEqual(Set([a.requestKey, b.requestKey, c.requestKey]).count, 3)
  }
}
