import AppKit
import XCTest

@testable import Winnow

final class SiteSearchTests: XCTestCase {
  private func site(
    _ title: String,
    _ url: String,
    id: String? = nil,
    source: SiteSource = .user
  ) -> SiteItem {
    SiteItem(id: id ?? title, title: title, url: url, source: source)
  }

  func testEmptyQueryShowsRecentSitesAndWindowsWithoutSectionHeader() async {
    await MainActor.run {
      let session = SearchSession()
      let github = site("GitHub", "https://github.com")
      let docs = site("Docs", "https://developer.apple.com")
      session.replaceWindows(with: [
        WindowItem(processIdentifier: 1, applicationName: "Xcode", title: "Winnow")
      ])
      session.replaceSites(
        with: [github, docs],
        usage: [
          github.id: SiteUsage(
            openCount: 3, lastOpenedAt: Date(timeIntervalSince1970: 200)),
          docs.id: SiteUsage(
            openCount: 1, lastOpenedAt: Date(timeIntervalSince1970: 100)),
        ])

      XCTAssertFalse(session.displayEntries.contains { $0.isSection })
      XCTAssertEqual(session.displayEntries.compactMap(\.site).map(\.id), [github.id, docs.id])
      XCTAssertEqual(session.displayEntries.compactMap(\.window).count, 1)
      XCTAssertEqual(session.contentState, .results)
    }
  }

  func testSiteAndWindowMatchesUseActionSections() async {
    await MainActor.run {
      let session = SearchSession()
      let github = site("GitHub", "https://github.com")
      let actions = site("GitHub Actions", "https://github.com/features/actions")
      session.replaceWindows(with: [
        WindowItem(processIdentifier: 2, applicationName: "GitHub", title: "Pull requests")
      ])
      session.replaceSites(with: [github, actions])
      session.updateQuery("github")

      XCTAssertEqual(
        session.displayEntries.map(\.displayTitle),
        ["最佳匹配", "切换窗口", "打开网站"])
      XCTAssertEqual(session.displayEntries[0].children.first?.site?.id, github.id)
      XCTAssertEqual(session.displayEntries[2].children.first?.site?.id, actions.id)
      XCTAssertEqual(session.selectedNode?.site?.id, github.id)
    }
  }

  func testPastedDomainBecomesTopOpenLinkWithoutCatalogEntry() async throws {
    try await MainActor.run {
      let session = SearchSession()
      session.replaceSites(with: [site("Example", "https://example.com")])
      session.updateQuery("github.com/openai")

      let section = try XCTUnwrap(session.displayEntries.first)
      XCTAssertEqual(section.displayTitle, "打开链接")
      let link = try XCTUnwrap(section.children.first?.linkURL)
      XCTAssertEqual(link.absoluteString, "https://github.com/openai")
      XCTAssertEqual(session.selectedNode?.linkURL, link)
    }
  }

  func testScopeFiltersBothSourcesAndResetKeepsCatalog() async {
    await MainActor.run {
      let session = SearchSession()
      let github = site("GitHub", "https://github.com")
      let window = WindowItem(processIdentifier: 3, applicationName: "Editor", title: "Notes")
      session.replaceWindows(with: [window])
      session.replaceSites(with: [github])

      session.setScope(.windows)
      XCTAssertFalse(session.displayEntries.contains { $0.isSection })
      XCTAssertTrue(session.displayVisibleNodes.allSatisfy { $0.site == nil })
      XCTAssertEqual(session.visibleWindows, [window])

      session.setScope(.sites)
      XCTAssertFalse(session.displayEntries.contains { $0.isSection })
      XCTAssertTrue(session.displayVisibleNodes.allSatisfy { $0.window == nil })
      XCTAssertEqual(session.displayVisibleNodes.compactMap(\.site), [github])

      session.setScope(.all)
      session.reset()
      XCTAssertEqual(session.allSites, [github])
      XCTAssertFalse(session.displayEntries.contains { $0.isSection })
      XCTAssertEqual(session.selectedNode?.site, github)
    }
  }

  func testBookmarkPrefixFiltersCatalogAndSuppressesDirectLinks() async {
    await MainActor.run {
      let session = SearchSession()
      let manual = site("Manual", "https://example.com/manual")
      let bookmark = site("Primary", "https://example.com/primary", source: .chromeBookmark)
      let backup = site("Backup", "https://example.com/backup", source: .chromeBookmarkBackup)
      session.replaceSites(with: [manual, bookmark, backup])
      session.replaceWindows(with: [
        WindowItem(processIdentifier: 1, applicationName: "Browser", title: "example.com")
      ])
      session.setScope(.windows)

      session.updateQuery("bM \t")
      XCTAssertEqual(session.displayVisibleNodes.compactMap(\.site), [backup, bookmark])
      XCTAssertTrue(session.entries.isEmpty)
      XCTAssertEqual(session.contentState, .results)

      session.updateQuery("BM example.com")
      XCTAssertEqual(session.displayVisibleNodes.compactMap(\.site), [backup, bookmark])
      XCTAssertTrue(session.displayVisibleNodes.compactMap(\.linkURL).isEmpty)
      XCTAssertTrue(session.entries.isEmpty)
      XCTAssertEqual(session.contentState, .results)

      session.updateQuery("bm example.com/manual")
      XCTAssertTrue(session.displayEntries.isEmpty)
      XCTAssertNil(session.selectedNodeID)
      XCTAssertEqual(session.contentState, .noMatches)

      session.updateQuery("example.com")
      XCTAssertEqual(session.scope, .windows)
      XCTAssertEqual(session.selectedWindow?.title, "example.com")
      XCTAssertTrue(session.displayVisibleNodes.compactMap(\.site).isEmpty)
    }
  }

  func testBookmarkPrefixEmptyStateIsIndependentOfWindowDiscovery() async {
    await MainActor.run {
      let session = SearchSession()
      session.updateQuery("bm ")
      XCTAssertEqual(session.contentState, .noMatches)

      session.beginLoading()
      XCTAssertEqual(session.contentState, .noMatches)

      session.requireAccessibilityPermission()
      XCTAssertEqual(session.contentState, .noMatches)

      let backup = site("Backup", "https://example.com", source: .chromeBookmarkBackup)
      session.replaceSites(with: [backup])
      XCTAssertEqual(session.selectedNode?.site, backup)
      XCTAssertEqual(session.contentState, .results)
    }
  }

  func testSearchTermCanReplacePrefixWhenApplyingShortcutScope() async {
    await MainActor.run {
      let session = SearchSession()
      let manual = site("Docs", "https://example.com/docs")
      let bookmark = site("Bookmark Docs", "https://example.com/bookmark", source: .chromeBookmark)
      session.replaceSites(with: [manual, bookmark])
      session.updateQuery("bm Docs")
      XCTAssertEqual(session.selectedNode?.site, bookmark)

      session.setScope(.windows)
      XCTAssertTrue(session.hasQueryScopePrefix)
      XCTAssertEqual(session.selectedNode?.site, bookmark)

      session.updateQuery(session.searchTerm)
      session.setScope(.sites)
      XCTAssertFalse(session.hasQueryScopePrefix)
      XCTAssertEqual(session.query, "Docs")
      XCTAssertEqual(session.scope, .sites)
      XCTAssertEqual(session.selectedNode?.site, manual)
    }
  }

  func testSiteDataStillDisplaysWhenAccessibilityIsDenied() async {
    await MainActor.run {
      let session = SearchSession()
      session.replaceSites(with: [site("GitHub", "https://github.com")])
      session.requireAccessibilityPermission()

      XCTAssertEqual(session.contentState, .results)
      XCTAssertNotNil(session.displayEntries.first?.site)
      XCTAssertFalse(session.displayEntries.first?.isSection ?? true)
    }
  }

  func testBackgroundWindowRefreshKeepsSelectedSite() async {
    await MainActor.run {
      let session = SearchSession()
      let github = site("GitHub", "https://github.com")
      session.replaceSites(with: [github])
      session.updateQuery("github")
      XCTAssertEqual(session.selectedNode?.site, github)

      session.replaceWindows(with: [
        WindowItem(processIdentifier: 8, applicationName: "Editor", title: "Notes")
      ])

      XCTAssertEqual(session.selectedNode?.site, github)
    }
  }

  func testSelectionMovesPastNonSelectableSectionRows() async {
    await MainActor.run {
      let session = SearchSession()
      let github = site("GitHub", "https://github.com")
      let docs = site("Docs", "https://developer.apple.com")
      session.replaceSites(with: [github, docs])
      session.updateQuery("com")

      XCTAssertFalse(session.displayEntries.first?.isSelectable ?? true)
      session.moveSelection(by: 1)
      XCTAssertNotNil(session.selectedNode)
      XCTAssertFalse(session.selectedNode?.isSection ?? true)
    }
  }

  func testWebURLDetectorRejectsSentencesAndAcceptsSchemes() {
    XCTAssertEqual(
      WebURLDetector.url(from: "example.com/path")?.absoluteString,
      "https://example.com/path")
    XCTAssertEqual(
      WebURLDetector.url(from: "http://example.com")?.absoluteString,
      "http://example.com/")
    XCTAssertNil(WebURLDetector.url(from: "how to search example.com"))
  }

  @MainActor
  func testEnterOpensSelectedSiteAndFallsBackToWebSearch() {
    let session = SearchSession()
    let github = site("GitHub", "https://github.com")
    session.replaceSites(with: [github])
    session.updateQuery("github")
    let controller = SearchPanelViewController(session: session)
    _ = controller.view
    controller.setPrimary(true)
    var openedSite: SiteItem?
    var searchedQuery: String?
    controller.onOpenSite = { openedSite = $0 }
    controller.onSearchWeb = { searchedQuery = $0 }

    XCTAssertTrue(
      controller.control(
        NSControl(), textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(openedSite, github)

    session.updateQuery("no such match")
    XCTAssertEqual(session.contentState, .noMatches)
    XCTAssertTrue(
      controller.control(
        NSControl(), textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(searchedQuery, "no such match")
  }

  @MainActor
  func testCommandShortcutsSwitchScopeAndExposeDismissibleChip() throws {
    let session = SearchSession()
    session.replaceWindows(with: [
      WindowItem(processIdentifier: 4, applicationName: "Editor", title: "Notes")
    ])
    session.replaceSites(with: [site("GitHub", "https://github.com")])
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    defer { panel.contentViewController = nil }
    controller.setPrimary(true)
    controller.view.layoutSubtreeIfNeeded()
    panel.onScopeShortcut = { [weak controller] in controller?.handleScopeShortcut($0) ?? false }

    func event(_ key: String) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
          context: nil, characters: key, charactersIgnoringModifiers: key,
          isARepeat: false, keyCode: 0))
    }

    func pill(_ scope: SearchScope) throws -> NSButton {
      try XCTUnwrap(
        controller.view.subviews.compactMap { $0 as? NSStackView }
          .first { $0.accessibilityLabel() == "搜索范围" }?
          .arrangedSubviews.compactMap { $0 as? NSButton }
          .first { $0.identifier?.rawValue == "scope.\(scope.rawValue)" })
    }

    panel.sendEvent(try event("2"))
    XCTAssertEqual(session.scope, .windows)
    controller.view.layoutSubtreeIfNeeded()
    XCTAssertEqual(try pill(.windows).accessibilityValue() as? Int, 1)
    XCTAssertEqual(try pill(.all).accessibilityValue() as? Int, 0)
    XCTAssertFalse(
      controller.view.subviews.compactMap { $0 as? NSButton }
        .contains { $0.title.contains("仅窗口") })

    panel.sendEvent(try event("3"))
    XCTAssertEqual(session.scope, .tabs)
    XCTAssertEqual(try pill(.tabs).accessibilityValue() as? Int, 1)

    panel.sendEvent(try event("4"))
    XCTAssertEqual(session.scope, .sites)
    XCTAssertEqual(try pill(.sites).accessibilityValue() as? Int, 1)

    panel.sendEvent(try event("1"))
    XCTAssertEqual(session.scope, .all)
    XCTAssertEqual(try pill(.all).accessibilityValue() as? Int, 1)
  }
}
