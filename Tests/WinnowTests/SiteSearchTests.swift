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

  func testEmptyQueryShowsRecentSitesAndWindowsInOneSection() async {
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

      let section = session.displayEntries.first
      XCTAssertEqual(section?.displayTitle, "最近使用")
      XCTAssertEqual(section?.children.compactMap(\.site).map(\.id), [github.id, docs.id])
      XCTAssertEqual(section?.children.compactMap(\.window).count, 1)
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
      XCTAssertTrue(session.displayEntries.flatMap(\.descendants).allSatisfy { $0.site == nil })
      XCTAssertEqual(session.visibleWindows, [window])

      session.setScope(.sites)
      XCTAssertTrue(session.displayEntries.flatMap(\.descendants).allSatisfy { $0.window == nil })
      XCTAssertEqual(session.displayEntries.flatMap(\.descendants).compactMap(\.site), [github])

      session.setScope(.all)
      session.reset()
      XCTAssertEqual(session.allSites, [github])
      XCTAssertTrue(session.displayEntries.contains { $0.isSection })
      XCTAssertFalse(session.selectedNode?.isSection ?? true)
    }
  }

  func testSiteDataStillDisplaysWhenAccessibilityIsDenied() async {
    await MainActor.run {
      let session = SearchSession()
      session.replaceSites(with: [site("GitHub", "https://github.com")])
      session.requireAccessibilityPermission()

      XCTAssertEqual(session.contentState, .results)
      XCTAssertNotNil(session.displayEntries.first?.children.first?.site)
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

    panel.sendEvent(try event("2"))
    XCTAssertEqual(session.scope, .windows)
    controller.view.layoutSubtreeIfNeeded()
    let search = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    let chip = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSButton }
        .first { $0.title == "仅窗口 ×" })
    XCTAssertLessThanOrEqual(search.frame.maxX, chip.frame.minX)
    XCTAssertTrue(
      !chip.isHidden)

    panel.sendEvent(try event("3"))
    XCTAssertEqual(session.scope, .sites)
    XCTAssertTrue(
      controller.view.subviews.compactMap { $0 as? NSButton }
        .contains { $0.title == "仅网站 ×" && !$0.isHidden })

    panel.sendEvent(try event("1"))
    XCTAssertEqual(session.scope, .all)
    XCTAssertTrue(
      controller.view.subviews.compactMap { $0 as? NSButton }
        .allSatisfy(\.isHidden))
  }
}
