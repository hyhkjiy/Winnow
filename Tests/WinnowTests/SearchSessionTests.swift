import Combine
import XCTest

@testable import Winnow

final class SearchSessionTests: XCTestCase {
  func testUnavailableAppsDoNotMasqueradeAsAnEmptySuccessfulScan() async {
    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [], unavailableApplicationCount: 1)
      XCTAssertEqual(session.contentState, .failed)
      XCTAssertEqual(session.unavailableApplicationCount, 1)
      session.replaceWindows(with: [])
      XCTAssertEqual(session.contentState, .emptyWindows)
      XCTAssertEqual(session.unavailableApplicationCount, 0)
    }
  }

  func testFiveHundredWindowsReuseTransliterationCacheAcrossContinuousQueries() async {
    let windows = (0..<500).map { index in
      WindowItem(
        processIdentifier: pid_t(index + 1),
        applicationName: "应用\(index)",
        title: "窗口\(index)"
      )
    }

    await MainActor.run {
      let session = SearchSession(transliterationCacheCapacity: 1_024)
      session.replaceWindows(with: windows)
      session.updateQuery("__missing_0__")
      let warmedComputationCount = session.transliterationCache.computationCount

      XCTAssertEqual(warmedComputationCount, 1_000)
      for index in 1...20 {
        session.updateQuery("__missing_\(index)__")
      }

      XCTAssertEqual(
        session.transliterationCache.computationCount,
        warmedComputationCount
      )
      XCTAssertEqual(session.transliterationCache.count, 1_000)
    }
  }

  func testRenamedTitleDoesNotMatchCachedOldTransliteration() async {
    let original = WindowItem(
      processIdentifier: 10,
      applicationName: "Editor",
      title: "旧文档"
    )
    let renamed = WindowItem(
      id: original.id,
      processIdentifier: original.processIdentifier,
      applicationName: original.applicationName,
      title: "新文档"
    )

    await MainActor.run {
      let session = SearchSession(transliterationCacheCapacity: 16)
      session.replaceWindows(with: [original])
      session.updateQuery("jiu")
      XCTAssertEqual(session.visibleWindows, [original])

      session.replaceWindows(with: [renamed])

      XCTAssertTrue(session.visibleWindows.isEmpty)
      XCTAssertEqual(session.contentState, .noMatches)
    }
  }

  func testTransliterationCacheGrowsToFitCorpusAndStaysWarm() async {
    let windows = (0..<500).map { index in
      WindowItem(
        processIdentifier: pid_t(index + 1),
        applicationName: "应用\(index)",
        title: "窗口\(index)"
      )
    }

    await MainActor.run {
      // 初始容量远小于语料（1000 个字符串）；FIFO 淘汰会让每轮搜索都全部重算。
      let session = SearchSession(transliterationCacheCapacity: 64)
      session.replaceWindows(with: windows)
      XCTAssertGreaterThanOrEqual(session.transliterationCache.capacity, 1_000)
      session.updateQuery("__missing_0__")
      let warmed = session.transliterationCache.computationCount
      for index in 1...5 {
        session.updateQuery("__missing_\(index)__")
      }
      XCTAssertEqual(session.transliterationCache.computationCount, warmed)
    }
  }

  func testTransliterationCacheReserveKeepsExistingEntries() {
    let cache = WindowSearchTransliterationCache(capacity: 4)
    for index in 0..<6 { _ = cache.transliteration(for: "窗口\(index)") }
    cache.reserveCapacity(10)
    XCTAssertEqual(cache.capacity, 10)
    XCTAssertEqual(cache.count, 4)
    let computed = cache.computationCount
    for index in 2..<6 { _ = cache.transliteration(for: "窗口\(index)") }
    XCTAssertEqual(cache.computationCount, computed)
    for index in 6..<12 { _ = cache.transliteration(for: "窗口\(index)") }
    XCTAssertEqual(cache.count, 10)
  }

  func testTransliterationCacheStaysWithinCapacity() {
    let cache = WindowSearchTransliterationCache(capacity: 8)

    for index in 0..<100 {
      _ = cache.transliteration(for: "窗口\(index)")
    }

    XCTAssertEqual(cache.count, 8)
  }

  func testBackgroundRefreshPreservesQuerySelectionAndResults() async {
    let item = window(
      processIdentifier: 10, bundleIdentifier: "test.app",
      applicationName: "Test", title: "Document"
    )
    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [item])
      session.updateQuery("Document")
      session.beginLoading(preservingResults: true)
      XCTAssertEqual(session.contentState, .results)
      XCTAssertEqual(session.query, "Document")
      XCTAssertEqual(session.selectedWindowID, item.id)
      XCTAssertEqual(session.allWindows, [item])
    }
  }

  func testRefreshSelectsNextSurvivingNeighborAndPreviousAtEnd() async {
    let windows = ["Alpha", "Beta", "Charlie", "Delta"].enumerated().map { index, name in
      window(
        processIdentifier: pid_t(index), bundleIdentifier: "test.\(name)", applicationName: name,
        title: name)
    }
    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: windows)
      session.selectWindow(id: windows[1].id)
      session.replaceWindows(with: [windows[3], windows[0], windows[2]])
      XCTAssertEqual(session.selectedNodeID, .window(windows[2].id))

      session.selectWindow(id: windows[3].id)
      session.replaceWindows(with: [windows[0], windows[2]])
      XCTAssertEqual(session.selectedNodeID, .window(windows[2].id))
      session.replaceWindows(with: [])
      XCTAssertNil(session.selectedNodeID)
      XCTAssertEqual(session.contentState, .emptyWindows)
    }
  }

  func testRefreshRetainsTargetSelectionWhenWindowIsStillPresent() async {
    let windows = ["First", "Second"].map {
      window(
        processIdentifier: 10, bundleIdentifier: "test.editor", applicationName: "Editor", title: $0
      )
    }
    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: windows)
      session.selectWindow(id: windows[1].id)
      session.replaceWindows(with: Array(windows.reversed()))
      XCTAssertEqual(session.selectedNodeID, .window(windows[1].id))
      XCTAssertEqual(session.selectedWindow, windows[1])
      XCTAssertEqual(session.allWindows.count, 2)
    }
  }

  func testRefreshPreservesSurvivingWindowWhenGroupBecomesSingleton() async throws {
    let anchor = window(
      processIdentifier: 1, bundleIdentifier: "test.anchor", applicationName: "Anchor",
      title: "Anchor")
    let windows = ["First", "Second"].map {
      window(
        processIdentifier: 10, bundleIdentifier: "test.editor", applicationName: "Editor", title: $0
      )
    }
    try await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [anchor] + windows)
      session.selectWindow(id: windows[1].id)
      session.replaceWindows(with: [anchor, windows[1]])
      XCTAssertEqual(session.selectedNodeID, .window(windows[1].id))
      XCTAssertNil(session.parentApplication(of: .window(windows[1].id)))

      session.replaceWindows(with: [anchor] + windows)
      let application = try XCTUnwrap(session.parentApplication(of: .window(windows[0].id)))
      session.selectNode(id: application.id)
      session.setApplicationExpanded(nodeID: application.id, expanded: false)
      session.replaceWindows(with: [anchor, windows[1]])
      XCTAssertEqual(
        session.selectedNodeID, .window(windows[1].id),
        "A selected application must follow its surviving child even when its group was collapsed")
    }
  }

  func testRefreshSkipsVanishedApplicationChildrenWhenChoosingNextApplication() async throws {
    let anchor = window(
      processIdentifier: 1, bundleIdentifier: "test.anchor", applicationName: "Anchor",
      title: "Anchor")
    let editor = ["First", "Second"].map {
      window(
        processIdentifier: 10, bundleIdentifier: "test.editor", applicationName: "Editor", title: $0
      )
    }
    let next = ["First", "Second"].map {
      window(
        processIdentifier: 20, bundleIdentifier: "test.next", applicationName: "Next", title: $0)
    }
    try await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [anchor] + editor + next)
      let editorGroup = try XCTUnwrap(session.parentApplication(of: .window(editor[0].id)))
      let nextGroup = try XCTUnwrap(session.parentApplication(of: .window(next[0].id)))
      session.selectNode(id: editorGroup.id)
      session.replaceWindows(with: [anchor] + next)
      XCTAssertEqual(session.selectedNodeID, nextGroup.id)
    }
  }

  func testQueryChangesKeepFirstMatchFallbackInsteadOfRefreshNeighborSelection() async {
    let windows = ["Alpha match", "Beta", "Charlie match"].enumerated().map { index, name in
      window(
        processIdentifier: pid_t(index), bundleIdentifier: "test.\(index)", applicationName: name,
        title: name)
    }
    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: windows)
      session.selectWindow(id: windows[1].id)
      session.updateQuery("match")
      XCTAssertEqual(session.selectedNodeID, .window(windows[0].id))
    }
  }

  func testQueryScopePrefixRequiresLeadingTokenAndWhitespace() async {
    await MainActor.run {
      let session = SearchSession()
      let prefixedQueries = [
        ("W\t  Notes ", "Notes"), ("bM\u{2003}Chrome", "Chrome"), ("w ", ""), ("BM\n", ""),
      ]
      for (raw, term) in prefixedQueries {
        session.updateQuery(raw)
        XCTAssertTrue(session.hasQueryScopePrefix, raw)
        XCTAssertEqual(session.searchTerm, term, raw)
        XCTAssertEqual(session.query, raw)
      }

      for raw in ["w", "bm", "w: Notes", "bmx Notes", "Notes w ", " w Notes"] {
        session.updateQuery(raw)
        XCTAssertFalse(session.hasQueryScopePrefix, raw)
        XCTAssertEqual(session.searchTerm, raw.trimmingCharacters(in: .whitespaces), raw)
        XCTAssertEqual(session.query, raw)
      }

      session.updateQuery("w ")
      session.reset()
      XCTAssertFalse(session.hasQueryScopePrefix)
      XCTAssertTrue(session.searchTerm.isEmpty)
    }
  }

  func testWindowPrefixKeepsDiscoveryStatesWhenSitesAreAvailable() async {
    await MainActor.run {
      let session = SearchSession()
      session.replaceSites(with: [SiteItem(title: "Docs", url: "https://example.com")])
      session.updateQuery("w ")
      XCTAssertEqual(session.contentState, .idle)

      session.beginLoading()
      XCTAssertEqual(session.contentState, .loading)

      session.requireAccessibilityPermission()
      XCTAssertEqual(session.contentState, .accessibilityPermissionRequired)

      session.replaceWindows(with: [], unavailableApplicationCount: 1)
      XCTAssertEqual(session.contentState, .failed)

      session.replaceWindows(with: [])
      XCTAssertEqual(session.contentState, .noMatches)
      XCTAssertTrue(session.displayEntries.isEmpty)
      XCTAssertNil(session.selectedNodeID)
    }
  }

  func testLoadingAndEmptyWindowStatesAreDistinct() async {
    await MainActor.run {
      let session = SearchSession()

      session.beginLoading()
      XCTAssertEqual(session.contentState, .loading)

      session.replaceWindows(with: [])
      XCTAssertEqual(session.contentState, .emptyWindows)
    }
  }

  func testPermissionAndFailureStatesAreDistinct() async {
    await MainActor.run {
      let session = SearchSession()

      session.requireAccessibilityPermission()
      XCTAssertEqual(
        session.contentState,
        .accessibilityPermissionRequired
      )

      session.failDiscovery()
      XCTAssertEqual(session.contentState, .failed)
    }
  }

  func testBuildsAdaptiveEntriesAndSelectsFirstVisibleWindow() async {
    let singleWindow = window(
      processIdentifier: 10,
      bundleIdentifier: "com.apple.Safari",
      applicationName: "Safari",
      title: "Project Notes"
    )
    let firstGroupedWindow = window(
      processIdentifier: 20,
      bundleIdentifier: "com.example.Code",
      applicationName: "Code",
      title: "Alpha"
    )
    let secondGroupedWindow = window(
      processIdentifier: 20,
      bundleIdentifier: "com.example.Code",
      applicationName: "Code",
      title: "Beta"
    )
    await MainActor.run {
      let session = SearchSession()

      session.replaceWindows(
        with: [singleWindow, secondGroupedWindow, firstGroupedWindow]
      )

      XCTAssertEqual(session.contentState, .results)
      XCTAssertEqual(session.entries.count, 2)
      XCTAssertTrue(session.entries[0].isApplication)
      XCTAssertEqual(session.entries[0].displayTitle, "Code (2)")
      XCTAssertEqual(
        session.entries[0].children.compactMap(\.window),
        [firstGroupedWindow, secondGroupedWindow]
      )
      XCTAssertFalse(session.entries[1].isApplication)
      XCTAssertEqual(
        session.entries[1].displayTitle,
        "Safari — Project Notes"
      )
      XCTAssertEqual(session.selectedNodeID, session.entries[0].id)
      XCTAssertEqual(session.selectedWindow, firstGroupedWindow)
    }
  }

  func testQueryRebuildsEntriesAndKeepsSelectionValid() async {
    let safari = window(
      processIdentifier: 10,
      bundleIdentifier: "com.apple.Safari",
      applicationName: "Safari",
      title: "Project Notes"
    )
    let code = window(
      processIdentifier: 20,
      bundleIdentifier: "com.example.Code",
      applicationName: "Code",
      title: "Winnow.swift"
    )
    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [safari, code])
      session.selectWindow(id: safari.id)

      session.updateQuery("winnow")

      XCTAssertEqual(session.visibleWindows, [code])
      XCTAssertEqual(session.selectedWindow, code)
      XCTAssertEqual(session.contentState, .results)

      session.updateQuery("missing")

      XCTAssertTrue(session.visibleWindows.isEmpty)
      XCTAssertNil(session.selectedWindow)
      XCTAssertEqual(session.contentState, .noMatches)
    }
  }

  func testMovesSelectionThroughVisibleWindowsWithWraparound() async {
    let first = window(
      processIdentifier: 10,
      bundleIdentifier: "com.example.First",
      applicationName: "First",
      title: "First"
    )
    let second = window(
      processIdentifier: 20,
      bundleIdentifier: "com.example.Second",
      applicationName: "Second",
      title: "Second"
    )
    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [first, second])

      XCTAssertEqual(session.selectedWindow, first)

      session.moveSelection(by: 1)
      XCTAssertEqual(session.selectedWindow, second)

      session.moveSelection(by: 1)
      XCTAssertEqual(session.selectedWindow, first)

      session.moveSelection(by: -1)
      XCTAssertEqual(session.selectedWindow, second)
    }
  }

  func testMovesSelectionAcrossApplicationsAndWindows() async {
    let first = window(
      processIdentifier: 10,
      bundleIdentifier: "com.example.Code",
      applicationName: "Code",
      title: "Alpha"
    )
    let second = window(
      processIdentifier: 10,
      bundleIdentifier: "com.example.Code",
      applicationName: "Code",
      title: "Beta"
    )
    let safari = window(
      processIdentifier: 20,
      bundleIdentifier: "com.apple.Safari",
      applicationName: "Safari",
      title: "Notes"
    )

    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [first, second, safari])

      XCTAssertTrue(session.selectedNode?.isApplication == true)
      XCTAssertEqual(session.selectedWindow, first)

      session.moveSelection(by: 1)
      XCTAssertEqual(session.selectedNode?.window, first)

      session.moveSelection(by: 1)
      XCTAssertEqual(session.selectedNode?.window, second)

      session.moveSelection(by: 1)
      XCTAssertEqual(session.selectedNode?.window, safari)
    }
  }

  func testTabNavigationEntersCollapsedGroupWhileArrowNavigationSkipsIt() async throws {
    let editor = ["First", "Second"].map {
      window(
        processIdentifier: 10,
        bundleIdentifier: "com.example.Code",
        applicationName: "Code",
        title: $0
      )
    }
    let next = window(
      processIdentifier: 20,
      bundleIdentifier: "com.example.Next",
      applicationName: "Next",
      title: "Next"
    )

    try await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: editor + [next])
      let application = try XCTUnwrap(session.entries.first)
      session.selectNode(id: application.children[1].id)
      session.setApplicationExpanded(nodeID: application.id, expanded: false)
      XCTAssertEqual(session.selectedNodeID, application.id)

      session.moveSelection(by: 1, enteringCollapsedNodes: true)
      XCTAssertTrue(session.isExpanded(application))
      XCTAssertEqual(session.selectedNodeID, application.children[0].id)

      session.setApplicationExpanded(nodeID: application.id, expanded: false)
      XCTAssertEqual(session.selectedNodeID, application.id)
      session.moveSelection(by: 1)
      XCTAssertEqual(session.selectedNodeID, .window(next.id))
    }
  }

  func testCollapseHidesChildrenAndSelectsApplication() async {
    let first = window(
      processIdentifier: 10,
      bundleIdentifier: "com.example.Code",
      applicationName: "Code",
      title: "Alpha"
    )
    let second = window(
      processIdentifier: 10,
      bundleIdentifier: "com.example.Code",
      applicationName: "Code",
      title: "Beta"
    )

    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [first, second])
      let application = try! XCTUnwrap(session.entries.first)
      session.selectWindow(id: first.id)

      session.setApplicationExpanded(
        nodeID: application.id,
        expanded: false
      )

      XCTAssertEqual(session.visibleNodes.map(\.id), [application.id])
      XCTAssertEqual(session.selectedNodeID, application.id)
      XCTAssertEqual(session.selectedWindow, first)

      session.setApplicationExpanded(
        nodeID: application.id,
        expanded: true
      )
      XCTAssertEqual(session.visibleNodes.count, 3)
    }
  }

  func testUnchangedExpansionDoesNotPublishSessionChange() async {
    let first = window(
      processIdentifier: 10,
      bundleIdentifier: "com.example.Code",
      applicationName: "Code",
      title: "Alpha"
    )
    let second = window(
      processIdentifier: 10,
      bundleIdentifier: "com.example.Code",
      applicationName: "Code",
      title: "Beta"
    )

    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [first, second])
      let application = try! XCTUnwrap(session.entries.first)
      var changeCount = 0
      let cancellable = session.objectWillChange.sink {
        changeCount += 1
      }

      session.setApplicationExpanded(
        nodeID: application.id,
        expanded: true
      )
      XCTAssertEqual(changeCount, 0)

      session.setApplicationExpanded(
        nodeID: application.id,
        expanded: false
      )
      XCTAssertEqual(changeCount, 1)

      session.setApplicationExpanded(
        nodeID: application.id,
        expanded: false
      )
      XCTAssertEqual(changeCount, 1)
      withExtendedLifetime(cancellable) {}
    }
  }

  func testHierarchyArrowsCollapseChildParentAndKeepParentSelected() async throws {
    try await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [
        window(
          processIdentifier: 10, bundleIdentifier: "test.app", applicationName: "Editor",
          title: "First"),
        window(
          processIdentifier: 10, bundleIdentifier: "test.app", applicationName: "Editor",
          title: "Second"),
      ])
      let parent = try XCTUnwrap(session.entries.first)
      session.selectNode(id: parent.children[1].id)

      session.navigateHierarchy(direction: -1)

      XCTAssertFalse(session.isExpanded(parent))
      XCTAssertEqual(session.selectedNodeID, parent.id)
      XCTAssertEqual(session.visibleNodes.map(\.id), [parent.id])
      session.navigateHierarchy(direction: 1)
      XCTAssertTrue(session.isExpanded(parent))
      XCTAssertEqual(session.selectedNodeID, parent.id)
      session.navigateHierarchy(direction: -1)
      session.navigateHierarchy(direction: -1)
      XCTAssertFalse(session.isExpanded(parent))
      XCTAssertEqual(session.selectedNodeID, parent.id)
    }
  }

  func testResetClearsSharedSearchState() async {
    let projectWindow = window(
      processIdentifier: 10,
      bundleIdentifier: "com.apple.Safari",
      applicationName: "Safari",
      title: "Project Notes"
    )

    await MainActor.run {
      let session = SearchSession()
      session.beginLoading()
      session.replaceWindows(with: [projectWindow])
      session.updateQuery("project")

      session.reset()

      XCTAssertEqual(session.query, "")
      XCTAssertEqual(session.phase, .idle)
      XCTAssertEqual(session.contentState, .idle)
      XCTAssertTrue(session.allWindows.isEmpty)
      XCTAssertTrue(session.entries.isEmpty)
      XCTAssertNil(session.selectedWindowID)
      XCTAssertNil(session.selectedNodeID)
      XCTAssertTrue(session.collapsedApplicationIDs.isEmpty)
    }
  }

  private func window(
    processIdentifier: pid_t,
    bundleIdentifier: String?,
    applicationName: String,
    title: String
  ) -> WindowItem {
    WindowItem(
      processIdentifier: processIdentifier,
      applicationBundleIdentifier: bundleIdentifier,
      applicationName: applicationName,
      title: title
    )
  }
}
