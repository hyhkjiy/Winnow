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
    XCTAssertFalse(session.displayEntries.contains { $0.isSection })
    XCTAssertEqual(session.displayEntries.first?.site, site)
    XCTAssertEqual(session.topLevelWorkCount(), 6)
    XCTAssertEqual(session.topLevelFacetCounts()[.all], 2)
    XCTAssertEqual(session.displayVisibleNodes.compactMap(\.work).count, 0)
    let controller = SearchPanelViewController(
      session: session,
      recordSearchHint: { false },
      modeSwitchShortcut: { .defaultModeSwitch })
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
    let switcherModeButton = try XCTUnwrap(
      controller.view.subviews.compactMap { findButton(id: "mode.switcher", in: $0) }.first)
    let workModeButton = try XCTUnwrap(
      controller.view.subviews.compactMap { findButton(id: "mode.workCenter", in: $0) }.first)
    XCTAssertFalse(switcherModeButton.isHidden)
    XCTAssertFalse(workModeButton.isHidden)
    XCTAssertEqual(switcherModeButton.attributedTitle.string, "切换")
    XCTAssertEqual(workModeButton.attributedTitle.string, "工作 6")
    var opens = 0
    session.showWorkCenter = { opens += 1 }
    session.replaceSites(with: [site, SiteItem(title: "New site", url: "https://new.example")])
    XCTAssertTrue(
      workModeButton.sendAction(
        try XCTUnwrap(workModeButton.action), to: workModeButton.target))
    await drainRendering()
    XCTAssertTrue(session.isWorkCenterOpen)
    XCTAssertEqual(workModeButton.attributedTitle.string, "工作")
    XCTAssertEqual(opens, 0)
    let shiftReturn = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    XCTAssertTrue(controller.handleScopeShortcut(shiftReturn))
    XCTAssertEqual(opens, 1)
    XCTAssertEqual(session.query, "")
    session.setScope(.windows)
    session.setScope(.tasks)
    session.reset()
    XCTAssertEqual(session.query, "")
    XCTAssertTrue(session.isWorkCenterOpen)
    XCTAssertEqual(session.workFilter, .tasks)
    session.setMode(.switcher)
    XCTAssertEqual(session.scope, .windows)
    session.showWorkCenter = nil
    session.replaceWork([])
    await drainRendering()
    XCTAssertEqual(workModeButton.attributedTitle.string, "工作")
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
    let controller = SearchPanelViewController(
      session: session,
      recordSearchHint: { false },
      modeSwitchShortcut: { .defaultModeSwitch })
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    let scopeBar = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSStackView }
        .first { $0.accessibilityLabel() == "搜索范围" })
    let topButtons = scopeBar.arrangedSubviews.compactMap { $0 as? NSButton }
      .filter { $0.identifier?.rawValue.hasPrefix("scope.") == true }
    let workModeButton = try XCTUnwrap(
      controller.view.subviews.compactMap { findButton(id: "mode.workCenter", in: $0) }.first)
    let workButtons = scopeBar.arrangedSubviews.compactMap { $0 as? NSButton }
      .filter { $0.identifier?.rawValue.hasPrefix("work.") == true }
    XCTAssertEqual(
      topButtons.map(\.attributedTitle.string),
      ["全部 4", "窗口 1", "标签页 1", "网站 2"])
    XCTAssertEqual(workModeButton.attributedTitle.string, "工作 2")
    XCTAssertTrue(workButtons.allSatisfy(\.isHidden))
    let expected: [SearchScope: Set<WindowSearchNodeID>] = [
      .all: [
        .window(window.id), .tab(tab.id), .site(bookmark.id), .site(site.id),
        .modeSwitch(.workCenter),
      ],
      .windows: [.window(window.id)], .tabs: [.tab(tab.id)],
      .sites: [.site(bookmark.id), .site(site.id)],
    ]
    for (index, scope) in SearchScope.topLevelScopes.enumerated() {
      let button = topButtons[index]
      XCTAssertTrue(button.sendAction(try XCTUnwrap(button.action), to: button.target))
      await drainRendering()
      XCTAssertEqual(session.query, "Same")
      XCTAssertEqual(session.effectiveScope, scope)
      XCTAssertFalse(session.isWorkCenterOpen)
      XCTAssertEqual(
        Set(session.displayVisibleNodes.filter(\.isSelectable).map(\.id)), expected[scope])
    }
    session.updateQuery("tb Same")
    XCTAssertEqual(session.scopeLabel, "标签页")
    XCTAssertEqual(session.displayVisibleNodes.compactMap(\.tab), [tab])
    session.updateQuery("bm Same")
    XCTAssertEqual(session.scopeLabel, "书签")
    XCTAssertEqual(session.displayVisibleNodes.compactMap(\.site), [bookmark])
    session.updateQuery("a Same")
    XCTAssertEqual(session.scopeLabel, "全部")
    XCTAssertFalse(session.isInWorkCenterView)
    XCTAssertEqual(
      Set(session.displayVisibleNodes.filter(\.isSelectable).map(\.id)),
      [.window(window.id), .tab(tab.id), .site(bookmark.id), .site(site.id)])
    session.updateQuery("wk Same")
    XCTAssertTrue(session.isInWorkCenterView)
    XCTAssertEqual(
      Set(session.displayVisibleNodes.filter(\.isSelectable).map(\.id)),
      [.work(conversation.key), .work(task.key)])
    XCTAssertTrue(topButtons[0].sendAction(try XCTUnwrap(topButtons[0].action), to: topButtons[0].target))
    XCTAssertEqual(session.query, "Same")
    XCTAssertEqual(session.effectiveScope, .all)
    XCTAssertFalse(session.isInWorkCenterView)

    var forwardedFlags: [NSEvent] = []
    panel.onFlagsChanged = { event in
      forwardedFlags.append(event)
      controller.handleFlagsChanged(event)
    }
    let cmdHold = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55))
    panel.sendEvent(cmdHold)
    XCTAssertEqual(forwardedFlags.count, 1)
    XCTAssertEqual(
      topButtons.map(\.attributedTitle.string),
      ["全部 ⌘1", "窗口 ⌘2", "标签页 ⌘3", "网站 ⌘4"])
    XCTAssertEqual(workModeButton.attributedTitle.string, "工作 2")

    let cmdShiftHold = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56))
    panel.sendEvent(cmdShiftHold)
    XCTAssertEqual(
      topButtons.map(\.attributedTitle.string),
      ["全部 4", "窗口 1", "标签页 1", "网站 2"])

    panel.sendEvent(cmdHold)
    XCTAssertEqual(
      topButtons.map(\.attributedTitle.string),
      ["全部 ⌘1", "窗口 ⌘2", "标签页 ⌘3", "网站 ⌘4"])
    let cmdRelease = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55))
    panel.sendEvent(cmdRelease)
    XCTAssertEqual(
      topButtons.map(\.attributedTitle.string),
      ["全部 4", "窗口 1", "标签页 1", "网站 2"])

    panel.sendEvent(cmdHold)
    controller.resetCommandShortcutHints()
    XCTAssertEqual(
      topButtons.map(\.attributedTitle.string),
      ["全部 4", "窗口 1", "标签页 1", "网站 2"])

    let cycleNext = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "}",
        charactersIgnoringModifiers: "]", isARepeat: false, keyCode: 30))
    for expectedScope in [SearchScope.windows, .tabs, .sites, .all] {
      XCTAssertTrue(controller.handleScopeShortcut(cycleNext))
      XCTAssertEqual(session.effectiveScope, expectedScope)
      XCTAssertFalse(session.isWorkCenterOpen)
    }

    XCTAssertTrue(
      workModeButton.sendAction(
        try XCTUnwrap(workModeButton.action), to: workModeButton.target))
    await drainRendering()
    XCTAssertTrue(session.isWorkCenterOpen)
    XCTAssertEqual(session.query, "Same")
    XCTAssertTrue(topButtons.allSatisfy(\.isHidden))
    XCTAssertFalse(workButtons.contains(where: \.isHidden))
    XCTAssertEqual(
      workButtons.map(\.attributedTitle.string),
      ["全部动态 2", "待处理 0", "等待回复 0", "待验收 0", "仅会话 1", "仅任务 1"])
    panel.sendEvent(cmdHold)
    XCTAssertEqual(
      workButtons.map(\.attributedTitle.string),
      ["全部动态 ⌘1", "待处理 ⌘2", "等待回复 ⌘3", "待验收 ⌘4", "仅会话 ⌘5", "仅任务 ⌘6"])
    panel.sendEvent(cmdRelease)

    let sessionsButton = try XCTUnwrap(
      workButtons.first { $0.identifier?.rawValue == "work.sessions" })
    XCTAssertTrue(sessionsButton.sendAction(try XCTUnwrap(sessionsButton.action), to: sessionsButton.target))
    await drainRendering()
    XCTAssertEqual(
      Set(session.displayVisibleNodes.filter(\.isSelectable).map(\.id)),
      [.work(conversation.key)])

    let tasksButton = try XCTUnwrap(
      workButtons.first { $0.identifier?.rawValue == "work.tasks" })
    XCTAssertTrue(tasksButton.sendAction(try XCTUnwrap(tasksButton.action), to: tasksButton.target))
    await drainRendering()
    XCTAssertEqual(
      Set(session.displayVisibleNodes.filter(\.isSelectable).map(\.id)),
      [.work(task.key)])

    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    for (key, filter) in [
      ("1", WorkScopeFilter.all), ("2", .next), ("3", .waiting), ("4", .review),
      ("5", .sessions), ("6", .tasks),
    ] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, characters: key,
          charactersIgnoringModifiers: key, isARepeat: false, keyCode: 18))
      XCTAssertTrue(controller.handleScopeShortcut(event))
      XCTAssertEqual(session.query, "Same")
      XCTAssertEqual(session.activeWorkFilter, filter)
      XCTAssertTrue(session.isWorkCenterOpen)
    }

    let toggleToSwitcher = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "\t",
        charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
    XCTAssertTrue(controller.handleScopeShortcut(toggleToSwitcher))
    XCTAssertFalse(session.isWorkCenterOpen)
    XCTAssertEqual(session.query, "Same")

    for (key, scope) in [
      ("1", SearchScope.all), ("2", .windows), ("3", .tabs), ("4", .sites),
    ] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, characters: key,
          charactersIgnoringModifiers: key, isARepeat: false, keyCode: 18))
      XCTAssertTrue(controller.handleScopeShortcut(event))
      XCTAssertEqual(session.query, "Same")
      XCTAssertEqual(session.effectiveScope, scope)
      XCTAssertFalse(session.isWorkCenterOpen)
    }

    var opened: WindowItem?
    controller.onActivateWindow = { opened = $0 }
    session.setScope(.windows)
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
    for prefix in ["a", "w", "tb", "bm", "wk", "s", "t", "p", "@", "@wait", "@run", "@error", "@review", "@next"] {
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
    func allButtons(in view: NSView) -> [NSButton] {
      view.subviews.flatMap { subview in
        (subview as? NSButton).map { [$0] } ?? []
      } + view.subviews.flatMap { allButtons(in: $0) }
    }
    XCTAssertEqual(session.contentState, .accessibilityPermissionRequired)
    let button = try XCTUnwrap(
      allButtons(in: controller.view)
        .first { $0.title == "Request Accessibility Permission" })
    XCTAssertFalse(button.isHidden)
    var permissionRequests = 0
    controller.onRequestAccessibility = { permissionRequests += 1 }
    button.performClick(nil)
    XCTAssertEqual(permissionRequests, 1)
    let workModeButton = try XCTUnwrap(
      controller.view.subviews.compactMap { findButton(id: "mode.workCenter", in: $0) }.first)
    XCTAssertEqual(workModeButton.attributedTitle.string, "工作 1")
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    var showedCenter = false
    session.showWorkCenter = { showedCenter = true }
    var opened: WorkItem?
    controller.onOpenWork = { opened = $0 }
    XCTAssertTrue(
      workModeButton.sendAction(
        try XCTUnwrap(workModeButton.action), to: workModeButton.target))
    XCTAssertTrue(session.isWorkCenterOpen)
    XCTAssertFalse(showedCenter)
    let shiftReturn = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    XCTAssertTrue(controller.handleScopeShortcut(shiftReturn))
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
  private func findButton(id: String, in view: NSView) -> NSButton? {
    if let button = view as? NSButton, button.identifier?.rawValue == id {
      return button
    }
    for subview in view.subviews {
      if let found = findButton(id: id, in: subview) {
        return found
      }
    }
    return nil
  }

  @MainActor
  private func drainRendering() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}
