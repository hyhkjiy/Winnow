import XCTest

@testable import Winnow

final class BrowserTabSearchTests: XCTestCase {
  @MainActor
  func testAttachesUniqueTitleAndFrameMatchWithoutConfusingScriptAndWindowServerIDs() throws {
    let frame = CGRect(x: 20, y: 40, width: 900, height: 700)
    let browserWindow = window(title: "Active page", serverID: 800, frame: frame)
    let otherWindow = window(title: "Other window", serverID: 17, frame: frame)
    let session = SearchSession()
    session.replaceWindows(with: [browserWindow, otherWindow])
    let tab = tab(windowID: 17, windowTitle: "Active page", frame: frame)
    session.replaceTabs(with: [tab])

    let app = try XCTUnwrap(session.entries.first)
    XCTAssertTrue(app.isApplication)
    let parent = try XCTUnwrap(app.children.first { $0.window?.id == browserWindow.id })
    XCTAssertEqual(parent.children.map(\.id), [.tab(tab.id)])
    XCTAssertTrue(app.children.first { $0.window?.id == otherWindow.id }!.children.isEmpty)
    XCTAssertEqual(session.visibleWindows.count, 2)
    XCTAssertEqual(session.visibleNodes.count, 4)
    session.selectNode(id: .tab(tab.id))
    XCTAssertNil(
      session.selectedWindow, "Selecting a tab must never implicitly target its host window")
    session.navigateHierarchy(direction: -1)
    XCTAssertEqual(session.selectedNodeID, parent.id)
    XCTAssertFalse(session.isExpanded(parent))
    XCTAssertEqual(session.visibleNodes.count, 3)
    session.navigateHierarchy(direction: -1)
    XCTAssertEqual(session.selectedNodeID, app.id)
    session.navigateHierarchy(direction: 1)
    XCTAssertTrue(session.isExpanded(app))
  }

  @MainActor
  func testChromeDecoratedTitleProducesOneWindowWithTabs() throws {
    let frame = CGRect(x: -884, y: -1080, width: 1920, height: 1080)
    for page in ["导出工具-途灵-后台管理", "Article - Google Chrome"] {
      for suffix in [" - Google Chrome", " - Google Chrome - James"] {
        let session = SearchSession()
        let original = window(title: page + suffix, frame: frame)
        let child = tab(windowTitle: page, frame: frame)
        session.replaceWindows(with: [original])
        session.replaceTabs(with: [child])
        let app = try XCTUnwrap(session.entries.first)
        XCTAssertEqual(app.children.count, 1)
        XCTAssertEqual(app.children.first?.window?.id, original.id)
        XCTAssertEqual(app.children.first?.children.map(\.id), [.tab(child.id)])
      }
    }
  }

  @MainActor
  func testChromeNormalizationDoesNotMergeAmbiguousOrUnrelatedWindows() throws {
    let frame = CGRect(x: 0, y: 0, width: 900, height: 700)
    for titles in [
      ["Page - Google Chrome - James", "Page - Google Chrome - Work"],
      ["Page", "Page - Google Chrome - James"],
      ["Page extra - Google Chrome - James"],
      ["Page - Google Chromeless"],
    ] {
      let session = SearchSession()
      session.replaceWindows(with: titles.map { window(title: $0, frame: frame) })
      session.replaceTabs(with: [tab(windowTitle: "Page", frame: frame)])
      let app = try XCTUnwrap(session.entries.first)
      XCTAssertEqual(app.children.count, titles.count + 1)
      XCTAssertTrue(app.children.filter { $0.window != nil }.allSatisfy { $0.children.isEmpty })
    }
  }

  @MainActor
  func testNormalizedTitleStillRequiresMatchingProcessAndFrame() throws {
    let frame = CGRect(x: 0, y: 0, width: 900, height: 700)
    let child = BrowserTab(
      browserBundleIdentifier: "com.google.Chrome", browserName: "Chrome", windowIdentifier: 1,
      windowTitle: "Page", title: "Article", url: "https://example.com", index: 1,
      nativeIdentifier: "1", windowFrame: frame, processIdentifier: 20)
    let session = SearchSession()
    session.replaceWindows(with: [window(title: "Page - Google Chrome - James", frame: frame)])
    session.replaceTabs(with: [child])
    XCTAssertEqual(session.entries.first?.children.count, 2)
    session.replaceTabs(with: [tab(windowTitle: "Page", frame: frame.offsetBy(dx: 100, dy: 0))])
    XCTAssertEqual(session.entries.first?.children.count, 2)
  }

  @MainActor
  func testAmbiguousOrMissingFramesKeepTabsInIndependentNonCloseableWindowGroups() throws {
    let frame = CGRect(x: 0, y: 0, width: 900, height: 700)
    for windows in [
      [window(title: "Page", frame: nil)],
      [window(title: "Page", frame: frame), window(title: "Page", frame: frame)],
    ] {
      let session = SearchSession()
      session.replaceWindows(with: windows)
      session.replaceTabs(with: [tab(windowTitle: "Page", frame: frame)])
      let app = try XCTUnwrap(session.entries.first)
      XCTAssertEqual(session.visibleWindows.count, windows.count)
      let synthetic = try XCTUnwrap(app.children.first { $0.window == nil })
      XCTAssertEqual(synthetic.children.count, 1)
      XCTAssertNil(synthetic.activationWindow)
      XCTAssertTrue(app.children.filter { $0.window != nil }.allSatisfy { $0.children.isEmpty })
    }
  }

  @MainActor
  func testMultipleScriptingWindowsCannotBothClaimOneAXWindow() throws {
    let frame = CGRect(x: 0, y: 0, width: 900, height: 700)
    let session = SearchSession()
    session.replaceWindows(with: [window(title: "Page", frame: frame)])
    session.replaceTabs(with: [
      tab(windowID: 1, windowTitle: "Page", frame: frame),
      tab(windowID: 2, windowTitle: "Page", frame: frame),
    ])
    let app = try XCTUnwrap(session.entries.first)
    XCTAssertEqual(app.children.count, 3)
    XCTAssertTrue(app.children.first { $0.window != nil }!.children.isEmpty)
    XCTAssertEqual(app.children.filter { $0.window == nil }.count, 2)
  }

  @MainActor
  func testTwoScriptFramesWithinToleranceOfSameAXFrameRemainUnmatched() throws {
    let session = SearchSession()
    session.replaceWindows(with: [
      window(
        title: "Page",
        frame: CGRect(x: 4, y: 0, width: 900, height: 700))
    ])
    session.replaceTabs(with: [
      tab(windowID: 1, windowTitle: "Page", frame: CGRect(x: 0, y: 0, width: 900, height: 700)),
      tab(windowID: 2, windowTitle: "Page", frame: CGRect(x: 8, y: 0, width: 900, height: 700)),
    ])
    let app = try XCTUnwrap(session.entries.first)
    XCTAssertEqual(app.children.count, 3)
    XCTAssertTrue(app.children.first { $0.window != nil }!.children.isEmpty)
  }

  @MainActor
  func testTitleAndURLQueriesFindDirectTabWithBreadcrumbAndKeepIndependentIdentity() throws {
    let session = SearchSession()
    session.replaceWindows(with: [window(title: "Unrelated")])
    let tab = tab(title: "中文资料", url: "https://example.com/reference")
    session.replaceTabs(with: [tab])
    for query in [" zhongwen ", "example.com/reference"] {
      session.updateQuery(query)
      XCTAssertEqual(session.entries.count, 1)
      let hit = try XCTUnwrap(session.entries.first)
      XCTAssertEqual(hit.id, .tab(tab.id))
      XCTAssertEqual(hit.tab, tab)
      XCTAssertEqual(hit.breadcrumb, "Chrome › Current page")
      XCTAssertEqual(session.contentState, .results)
      XCTAssertNil(session.selectedWindow)
      XCTAssertTrue(session.visibleWindows.isEmpty)
    }
    session.updateQuery("missing")
    XCTAssertEqual(session.contentState, .noMatches)
  }

  @MainActor
  func testWindowPrefixKeepsRealWindowGroupsAndExcludesAttachedAndUnmatchedTabs() throws {
    let session = SearchSession()
    let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
    let browserWindows = [window(title: "Current page", frame: frame), window(title: "Second")]
    let attached = tab(title: "Tab only", frame: frame)
    let unmatched = tab(windowID: 2, windowTitle: "Script only", title: "Tab only")
    session.replaceWindows(with: browserWindows)
    session.replaceTabs(with: [attached, unmatched])
    session.setScope(.sites)

    session.updateQuery("w ")
    let group = try XCTUnwrap(session.entries.first)
    XCTAssertTrue(group.isApplication)
    XCTAssertEqual(group.descendants.map(\.id), browserWindows.map { .window($0.id) })
    XCTAssertEqual(session.visibleWindows, browserWindows)
    XCTAssertEqual(session.selectedNodeID, group.id)
    XCTAssertEqual(session.contentState, .results)

    session.updateQuery("W Current")
    XCTAssertEqual(session.visibleWindows, [browserWindows[0]])
    XCTAssertEqual(session.selectedWindow, browserWindows[0])

    session.updateQuery("w Tab only")
    XCTAssertTrue(session.entries.isEmpty)
    XCTAssertTrue(session.displayEntries.isEmpty)
    XCTAssertNil(session.selectedNodeID)
    XCTAssertEqual(session.contentState, .noMatches)

    session.updateQuery("")
    XCTAssertEqual(session.scope, .sites)
    XCTAssertTrue(session.displayEntries.isEmpty)

    session.setScope(.windows)
    session.updateQuery("Tab only")
    XCTAssertTrue(session.displayEntries.isEmpty)
    session.setScope(.tabs)
    XCTAssertEqual(session.displayVisibleNodes.compactMap(\.tab), [attached, unmatched])
  }

  @MainActor
  func testTabResultsSurviveIndependentWindowRefreshAndResetClearsFailureHint() {
    let session = SearchSession()
    session.beginLoading()
    session.replaceTabs(with: [tab()], unavailableBrowsers: ["Safari"])
    session.replaceWindows(with: [])
    XCTAssertEqual(session.contentState, .results)
    XCTAssertEqual(session.unavailableBrowsers, ["Safari"])
    session.replaceWindows(with: [window(title: "New window")])
    XCTAssertEqual(session.allTabs.count, 1)
    session.beginLoading()
    XCTAssertEqual(session.allTabs.count, 1)
    session.reset()
    XCTAssertTrue(session.allTabs.isEmpty)
    XCTAssertTrue(session.unavailableBrowsers.isEmpty)
  }

  private func window(title: String, serverID: UInt32? = nil, frame: CGRect? = nil) -> WindowItem {
    WindowItem(
      processIdentifier: 10, applicationBundleIdentifier: "com.google.Chrome",
      applicationName: "Chrome", title: title, windowServerIdentifier: serverID, frame: frame)
  }

  private func tab(
    windowID: Int = 1, windowTitle: String = "Current page", title: String = "Article",
    url: String = "https://example.com", frame: CGRect? = nil
  ) -> BrowserTab {
    BrowserTab(
      browserBundleIdentifier: "com.google.Chrome", browserName: "Chrome",
      windowIdentifier: windowID, windowTitle: windowTitle, title: title, url: url, index: 1,
      nativeIdentifier: "tab-\(windowID)", windowFrame: frame)
  }
}
