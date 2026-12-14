import AppKit
import XCTest

@testable import Winnow

final class LauncherScopeTests: XCTestCase {
  @MainActor
  func testHomeKeepsRecentResourcesAheadOfSixWorkItemsAndResets() async throws {
    let session = SearchSession()
    let recent = WindowItem(processIdentifier: 10, applicationName: "Editor", title: "Recent")
    let site = SiteItem(title: "Recent site", url: "https://example.com")
    session.replaceWork(
      (0..<6).map {
        WorkItem(
          source: $0 < 3 ? .codex : .bosun, id: "\($0)", project: "Project \($0 / 3)",
          title: "Work \($0)", status: $0 < 3 ? .waiting : .unread, updated: Date())
      })
    session.beginLoading()
    session.replaceSites(with: [site])
    session.replaceWindows(with: [recent])
    XCTAssertEqual(session.displayEntries.first?.displayTitle, "最近使用")
    XCTAssertEqual(session.displayEntries.last?.displayTitle, "工作中心 · 6 条动态")
    XCTAssertEqual(session.displayVisibleNodes.compactMap(\.work).count, 0)
    XCTAssertNotEqual(session.selectedNode?.kind, .workOverview)
    let controller = SearchPanelViewController(session: session, recordSearchHint: { false })
    let panel = SearchPanel(
      contentRect: NSRect(x: 100, y: 100, width: 640, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.setContentSize(NSSize(width: 640, height: 400))
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    panel.orderFront(nil)
    await drainRendering()
    controller.view.layoutSubtreeIfNeeded()
    try capture(controller.view, name: "home")
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    var opens = 0
    session.showWorkCenter = { opens += 1 }
    session.selectNode(id: session.displayEntries.last?.id)
    session.replaceSites(with: [site, SiteItem(title: "New site", url: "https://new.example")])
    XCTAssertEqual(session.selectedNode?.kind, .workOverview)
    XCTAssertNil(CloseCommandTarget(node: try XCTUnwrap(session.selectedNode)))
    XCTAssertTrue(
      controller.control(
        search, textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(opens, 1)
    XCTAssertEqual(session.query, "")
    session.setScope(.tasks)
    session.reset()
    XCTAssertEqual(session.query, "")
    XCTAssertEqual(session.scope, .all)
  }

  @MainActor
  func testAllSixVisibleScopesPreserveTermAndSeparateSameNamedTargets() async throws {
    let session = SearchSession()
    let window = WindowItem(processIdentifier: 10, applicationName: "Editor", title: "Same")
    let tab = BrowserTab(
      browserBundleIdentifier: "com.apple.Safari", browserName: "Safari",
      windowIdentifier: 1, windowTitle: "Browser", title: "Same", url: "https://tab.example",
      index: 1)
    let bookmark = SiteItem(title: "Same", url: "https://bookmark.example", source: .chromeBookmark)
    let site = SiteItem(title: "Same", url: "https://site.example")
    let conversation = WorkItem(
      source: .codex, id: "session", project: "Project", title: "Same",
      status: .ended, updated: Date())
    let task = WorkItem(
      source: .bosun, id: "task", project: "Project", title: "Same",
      status: .unknown, updated: Date())
    session.replaceWindows(with: [window])
    session.replaceTabs(with: [tab])
    session.replaceSites(with: [bookmark, site])
    session.replaceWork([conversation, task])
    session.updateQuery("Same")
    let controller = SearchPanelViewController(session: session, recordSearchHint: { false })
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    let control = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
    XCTAssertEqual(
      (0..<control.segmentCount).map { control.label(forSegment: $0) },
      ["全部", "窗口", "标签页", "网站", "会话", "任务"])
    let expected: [SearchScope: Set<WindowSearchNodeID>] = [
      .all: [
        .window(window.id), .tab(tab.id), .site(bookmark.id), .site(site.id),
        .work(conversation.key), .work(task.key),
      ],
      .windows: [.window(window.id)], .tabs: [.tab(tab.id)],
      .sites: [.site(bookmark.id), .site(site.id)],
      .sessions: [.work(conversation.key)], .tasks: [.work(task.key)],
    ]
    for (index, scope) in SearchScope.allCases.enumerated() {
      control.selectedSegment = index
      XCTAssertTrue(control.sendAction(try XCTUnwrap(control.action), to: control.target))
      await drainRendering()
      XCTAssertEqual(session.query, "Same")
      XCTAssertEqual(session.effectiveScope, scope)
      XCTAssertEqual(
        Set(session.displayVisibleNodes.filter(\.isSelectable).map(\.id)), expected[scope])
      XCTAssertEqual(control.selectedSegment, index)
    }
    session.updateQuery("bm Same")
    XCTAssertEqual(session.scopeLabel, "书签")
    XCTAssertEqual(session.displayVisibleNodes.compactMap(\.site), [bookmark])
    control.selectedSegment = 0
    XCTAssertTrue(control.sendAction(try XCTUnwrap(control.action), to: control.target))
    XCTAssertEqual(session.query, "Same")
    XCTAssertEqual(session.effectiveScope, .all)

    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    var opened: WindowItem?
    controller.onActivateWindow = { opened = $0 }
    session.selectWindow(id: window.id)
    session.replaceWork([
      WorkItem(
        source: .codex, id: "new", project: "Project", title: "Same",
        status: .waiting, updated: Date()), conversation, task,
    ])
    await drainRendering()
    XCTAssertTrue(
      controller.control(
        search, textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(opened, window)

    for (key, scope) in [("1", SearchScope.all), ("2", .windows), ("3", .sites)] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero,
          modifierFlags: .command, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
          characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 18))
      XCTAssertTrue(controller.handleScopeShortcut(event))
      XCTAssertEqual(session.query, "Same")
      XCTAssertEqual(session.effectiveScope, scope)
    }
    session.replaceWork([])
    session.setScope(.all)
    XCTAssertEqual(
      Set(session.displayVisibleNodes.filter(\.isSelectable).map(\.kind)), [.window, .tab, .site])
  }

  @MainActor
  func testScopedEmptyResultsStayLocalAndOrdinaryQueriesKeepWebFallback() throws {
    let session = SearchSession()
    session.replaceWindows(with: [])
    let controller = SearchPanelViewController(session: session, recordSearchHint: { false })
    controller.loadViewIfNeeded()
    controller.setPrimary(true)
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    var searches: [String] = []
    controller.onSearchWeb = { searches.append($0) }
    func confirm() {
      XCTAssertTrue(
        controller.control(
          search, textView: NSTextView(),
          doCommandBy: #selector(NSResponder.insertNewline(_:))))
    }
    for prefix in ["w", "bm", "s", "t", "p", "@", "@wait", "@run", "@error", "@review", "@next"] {
      session.updateQuery("\(prefix) missing.example")
      XCTAssertTrue(session.displayEntries.isEmpty, prefix)
      confirm()
    }
    for scope in [SearchScope.windows, .tabs, .sessions, .tasks] {
      session.updateQuery("missing.example")
      session.setScope(scope)
      confirm()
    }
    XCTAssertTrue(searches.isEmpty)
    for scope in [SearchScope.all, .sites] {
      session.setScope(scope)
      session.updateQuery("missing words")
      confirm()
    }
    XCTAssertEqual(searches, ["missing words", "missing words"])
  }

  @MainActor
  func testNativePanelShowsPermissionAlongsideUsableWorkResults() async throws {
    let session = SearchSession()
    session.replaceWork([
      WorkItem(
        source: .codex, id: "work", project: "Project", title: "Work",
        status: .waiting, updated: Date())
    ])
    session.requireAccessibilityPermission()
    let controller = SearchPanelViewController(session: session, recordSearchHint: { false })
    let panel = SearchPanel(
      contentRect: NSRect(x: 100, y: 100, width: 640, height: 350),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.setContentSize(NSSize(width: 640, height: 350))
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    panel.orderFront(nil)
    await drainRendering()
    controller.view.layoutSubtreeIfNeeded()
    XCTAssertEqual(session.contentState, .results)
    let button = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSButton }
        .first { $0.title == "授予窗口权限" })
    XCTAssertFalse(button.isHidden)
    XCTAssertTrue(
      controller.view.subviews.compactMap { $0 as? NSTextField }
        .contains { !$0.isHidden && $0.stringValue.contains("窗口不可用") })
    var permissionRequests = 0
    controller.onRequestAccessibility = { permissionRequests += 1 }
    button.performClick(nil)
    XCTAssertEqual(permissionRequests, 1)
    let scopes = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSSegmentedControl }.first)
    XCTAssertGreaterThan(scopes.frame.width, 0)
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    var showedCenter = false
    session.showWorkCenter = { showedCenter = true }
    var opened: WorkItem?
    controller.onOpenWork = { opened = $0 }
    XCTAssertTrue(
      controller.control(
        search, textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertTrue(showedCenter)
    XCTAssertNil(opened)
    session.updateQuery("@next")
    XCTAssertTrue(
      controller.control(
        search, textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(opened?.id, "work")
    session.updateQuery("")
    await drainRendering()
    controller.view.layoutSubtreeIfNeeded()
    try capture(controller.view, name: "permission")
  }

  @MainActor
  private func capture(_ view: NSView, name: String) throws {
    guard let directory = ProcessInfo.processInfo.environment["WINNOW_UI_CAPTURE_DIR"] else {
      return
    }
    view.displayIfNeeded()
    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
  }

  @MainActor
  private func drainRendering() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}
