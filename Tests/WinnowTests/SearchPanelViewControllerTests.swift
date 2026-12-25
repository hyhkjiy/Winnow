import AppKit
import XCTest

@testable import Winnow

final class SearchPanelViewControllerTests: XCTestCase {
  @MainActor
  func testTypedPrefixesShowTypeBadgesAndKeepEmptySearchLocal() async throws {
    let session = SearchSession()
    session.replaceWindows(with: [
      WindowItem(processIdentifier: 10, applicationName: "Bosun", title: "Dashboard")
    ])
    session.replaceSites(with: [
      SiteItem(title: "Superset", url: "https://example.com/", source: .chromeBookmarkBackup)
    ])
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    defer { panel.contentViewController = nil }
    controller.setPrimary(true)
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    controller.onSearchWeb = { _ in XCTFail("A prefixed query must stay local") }

    func typeQuery(_ query: String) async {
      search.stringValue = query
      controller.controlTextDidChange(
        Notification(name: NSControl.textDidChangeNotification, object: search))
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
      controller.view.layoutSubtreeIfNeeded()
    }
    func labels(in view: NSView) -> [NSTextField] {
      view.subviews.compactMap { $0 as? NSTextField } + view.subviews.flatMap { labels(in: $0) }
    }
    var colors: [NSColor] = []
    for (query, type, name) in [("w Bosun", "窗口", "Dashboard"), ("bm super", "书签", "Superset")] {
      await typeQuery(query)
      let node = try XCTUnwrap(session.selectedNode)
      let row = outline.row(forItem: node)
      let cell = try XCTUnwrap(
        outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)
      cell.layoutSubtreeIfNeeded()
      let fields = labels(in: cell)
      let badge = try XCTUnwrap(fields.first { $0.stringValue == type })
      let dot = try XCTUnwrap(fields.first { $0.stringValue == "·" })
      let title = try XCTUnwrap(cell.textField)
      XCTAssertEqual(title.stringValue, name)
      XCTAssertEqual(title.accessibilityLabel(), "\(type) · \(name)")
      XCTAssertGreaterThanOrEqual(badge.bounds.width, badge.intrinsicContentSize.width)
      XCTAssertLessThan(
        badge.convert(badge.bounds, to: cell).maxX, dot.convert(dot.bounds, to: cell).minX)
      XCTAssertLessThan(
        dot.convert(dot.bounds, to: cell).maxX, title.convert(title.bounds, to: cell).minX)
      let box = try XCTUnwrap(
        sequence(first: badge as NSView, next: { $0.superview }).compactMap { $0 as? NSBox }.first)
      colors.append(box.fillColor)
    }
    XCTAssertNotEqual(colors[0], colors[1])
    await typeQuery("bm missing.example")
    XCTAssertNil(session.selectedNode)
    XCTAssertTrue(
      controller.control(
        search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
    let shortcut = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "1",
        charactersIgnoringModifiers: "1",
        isARepeat: false, keyCode: 18))
    XCTAssertTrue(controller.handleScopeShortcut(shortcut))
    XCTAssertEqual(search.stringValue, "missing.example")
    XCTAssertNotNil(session.selectedNode?.linkURL)
  }

  func testFocusedSearchEditorStaysBetweenSearchAndCancelButtons() async throws {
    try await MainActor.run {
      let controller = SearchPanelViewController(session: SearchSession())
      let panel = SearchPanel(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 240),
        styleMask: [.borderless], backing: .buffered, defer: false)
      panel.contentViewController = controller
      panel.setContentSize(NSSize(width: 640, height: 240))
      controller.setPrimary(true)
      controller.view.layoutSubtreeIfNeeded()
      let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
      let cell = try XCTUnwrap(search.cell as? NSSearchFieldCell)
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        panel.appearance = NSAppearance(named: appearance)
        for query in ["", "中文窗口 " + String(repeating: "long search ", count: 12)] {
          panel.makeFirstResponder(nil)
          search.stringValue = query
          XCTAssertTrue(panel.makeFirstResponder(search))
          let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)
          let editorRect = editor.convert(editor.bounds, to: search)
          let textRect = cell.searchTextRect(forBounds: search.bounds)
          XCTAssertEqual(editorRect.minX, textRect.minX, accuracy: 0.5)
          XCTAssertGreaterThanOrEqual(
            editorRect.minX, cell.searchButtonRect(forBounds: search.bounds).maxX)
          XCTAssertLessThanOrEqual(
            editorRect.maxX, cell.cancelButtonRect(forBounds: search.bounds).minX)
        }
      }
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
  }

  func testLongListFitsVisibleWidthAcrossScrollbarStylesAndPanelResizing() async throws {
    try await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(
        with: (0..<40).map {
          WindowItem(
            processIdentifier: pid_t($0 / 3 + 10), applicationName: "App \($0 / 3)",
            title: "Window \($0) " + String(repeating: "Long title ", count: 20))
        })
      let controller = SearchPanelViewController(session: session)
      let panel = SearchPanel(
        contentRect: NSRect(x: 0, y: 0, width: 720, height: 500),
        styleMask: [.borderless], backing: .buffered, defer: false)
      panel.contentViewController = controller
      let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
      let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
      for style in [NSScroller.Style.legacy, .overlay] {
        scroll.scrollerStyle = style
        for width: CGFloat in [640, 400, 640] {
          panel.setContentSize(NSSize(width: width, height: 500))
          controller.view.layoutSubtreeIfNeeded()
          scroll.tile()
          let group = try XCTUnwrap(session.entries.last)
          let row = outline.row(forItem: group)
          outline.scrollRowToVisible(row)
          outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
          controller.view.layoutSubtreeIfNeeded()
          let rowView = try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: true))
          XCTAssertEqual(outline.frame.width, scroll.contentView.bounds.width, accuracy: 0.5)
          XCTAssertLessThanOrEqual(rowView.frame.maxX, scroll.contentView.bounds.maxX + 0.5)
          let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true))
          cell.layoutSubtreeIfNeeded()
          let count = try XCTUnwrap(
            cell.subviews.compactMap { $0 as? NSTextField }
              .first { $0.stringValue == "3 个窗口" })
          XCTAssertGreaterThanOrEqual(count.frame.width, count.intrinsicContentSize.width)
          XCTAssertLessThanOrEqual(
            count.convert(count.bounds, to: outline).maxX,
            scroll.contentView.bounds.maxX)
          XCTAssertEqual(scroll.contentView.bounds.minX, 0)
          let child = try XCTUnwrap(group.children.first)
          let childRow = outline.row(forItem: child)
          outline.scrollRowToVisible(childRow)
          // Native table sizing can briefly outgrow the viewport while it is resized.
          outline.setFrameSize(
            NSSize(width: outline.frame.width + 200, height: outline.frame.height))
          outline.scrollToVisible(
            NSRect(x: 200, y: outline.rect(ofRow: childRow).minY, width: 600, height: 42))
          XCTAssertEqual(scroll.contentView.bounds.minX, 0)
          XCTAssertEqual(
            scroll.contentView.constrainBoundsRect(
              scroll.contentView.bounds.offsetBy(dx: 100, dy: 0)
            ).minX,
            0)
          scroll.tile()
        }
      }
      panel.contentViewController = nil
    }
  }

  @MainActor
  func testExpandingGroupsAfterReloadDoesNotWidenOutlineOrAllowHorizontalScroll() async throws {
    let session = SearchSession()
    let initialWindows =
      (0..<12).map {
        WindowItem(
          processIdentifier: pid_t(100 + $0), applicationName: "Editor \($0)",
          title: "Document \($0)")
      } + [
        WindowItem(processIdentifier: 200, applicationName: "ChatGPT", title: "ChatGPT"),
        WindowItem(processIdentifier: 200, applicationName: "ChatGPT", title: "ChatGPT"),
        WindowItem(
          processIdentifier: 300, applicationBundleIdentifier: "com.google.Chrome",
          applicationName: "Google Chrome", title: "Browser Window"),
      ]
    let tabs = [
      BrowserTab(
        browserBundleIdentifier: "com.google.Chrome", browserName: "Google Chrome",
        windowIdentifier: 1, windowTitle: "Browser Window", title: "Tab One",
        url: "https://example.com/1", index: 1, processIdentifier: 300),
      BrowserTab(
        browserBundleIdentifier: "com.google.Chrome", browserName: "Google Chrome",
        windowIdentifier: 1, windowTitle: "Browser Window", title: "Tab Two",
        url: "https://example.com/2", index: 2, processIdentifier: 300),
    ]
    session.replaceWindows(with: initialWindows)
    session.replaceTabs(with: tabs)

    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 500),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.setContentSize(NSSize(width: 640, height: 500))
    defer { panel.contentViewController = nil }

    controller.setPrimary(true)
    controller.view.layoutSubtreeIfNeeded()
    await drainScheduledRendering()

    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)

    let refreshedWindows =
      Array(initialWindows.dropLast()) + [
        WindowItem(
          processIdentifier: 300, applicationBundleIdentifier: "com.google.Chrome",
          applicationName: "Google Chrome", title: "Browser Window Updated")
      ]
    session.replaceWindows(with: refreshedWindows)
    let chatGPTGroup = try XCTUnwrap(
      session.displayEntries.first {
        $0.isApplication && $0.activationWindow?.applicationName == "ChatGPT"
      })
    session.setApplicationExpanded(nodeID: chatGPTGroup.id, expanded: true)
    if let browserNode = session.displayEntries.first(where: {
      $0.isExpandable && !$0.children.isEmpty && $0.id != chatGPTGroup.id
    }) {
      session.setApplicationExpanded(nodeID: browserNode.id, expanded: true)
      if let nestedWindow = browserNode.children.first(where: { $0.isExpandable }) {
        session.setApplicationExpanded(nodeID: nestedWindow.id, expanded: true)
      }
    }
    await drainScheduledRendering()

    XCTAssertFalse(outline.autoresizesOutlineColumn)
    XCTAssertEqual(outline.frame.width, scroll.contentView.bounds.width, accuracy: 0.5)
    XCTAssertEqual(
      try XCTUnwrap(outline.tableColumns.first).width, scroll.contentView.bounds.width,
      accuracy: 0.5)

    let groupRow = outline.row(forItem: chatGPTGroup)
    XCTAssertGreaterThanOrEqual(groupRow, 0)
    let rowView = try XCTUnwrap(outline.rowView(atRow: groupRow, makeIfNecessary: true))
    XCTAssertLessThanOrEqual(rowView.frame.maxX, scroll.contentView.bounds.maxX + 0.5)
    let cell = try XCTUnwrap(outline.view(atColumn: 0, row: groupRow, makeIfNecessary: true))
    cell.layoutSubtreeIfNeeded()
    let countLabel = try XCTUnwrap(
      cell.subviews.compactMap { $0 as? NSTextField }
        .first { $0.stringValue == "2 个窗口" })
    XCTAssertGreaterThanOrEqual(countLabel.frame.width, countLabel.intrinsicContentSize.width)
    XCTAssertLessThanOrEqual(
      countLabel.convert(countLabel.bounds, to: outline).maxX,
      scroll.contentView.bounds.maxX)

    scroll.contentView.scroll(to: NSPoint(x: 24, y: 10))
    XCTAssertEqual(scroll.contentView.bounds.minX, 0)
    XCTAssertEqual(scroll.contentView.bounds.minY, 10)
  }

  func testReturnTogglesGroupWithoutActivatingAnArbitraryWindow() async {
    await MainActor.run {
      let session = SearchSession()
      let windows = ["First", "Second"].map {
        WindowItem(processIdentifier: 0, applicationName: "Editor", title: $0)
      }
      session.replaceWindows(with: windows)
      let controller = SearchPanelViewController(session: session)
      _ = controller.view
      controller.setPrimary(true)
      var activated: WindowItem?
      controller.onActivateWindow = { activated = $0 }
      let group = session.entries[0]
      session.selectNode(id: group.id)
      let wasExpanded = session.isExpanded(group)

      XCTAssertTrue(
        controller.control(
          NSControl(), textView: NSTextView(),
          doCommandBy: #selector(NSResponder.insertNewline(_:))))
      XCTAssertEqual(session.isExpanded(group), !wasExpanded)
      XCTAssertNil(activated)

      _ = controller.control(
        NSControl(), textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:)))
      XCTAssertEqual(session.isExpanded(group), wasExpanded)
      XCTAssertNil(activated)
      session.selectNode(id: group.children[0].id)
      _ = controller.control(
        NSControl(), textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:)))
      XCTAssertEqual(activated, windows[0])
    }
  }

  func testSubtitleDoesNotCompressWindowTitleToItsOwnWidth() async {
    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [
        WindowItem(processIdentifier: 0, applicationName: "Finder", title: "Downloads")
      ])
      let controller = SearchPanelViewController(session: session)
      let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 180),
        styleMask: [.borderless], backing: .buffered, defer: false)
      panel.contentViewController = controller
      panel.setContentSize(NSSize(width: 640, height: 180))
      controller.view.layoutSubtreeIfNeeded()
      let scroll = controller.view.subviews.compactMap { $0 as? NSScrollView }.first!
      let outline = scroll.documentView as! NSOutlineView
      let cell = outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as! NSTableCellView
      cell.layoutSubtreeIfNeeded()
      let title = cell.textField!
      XCTAssertEqual(title.stringValue, "Downloads")
      XCTAssertGreaterThan(title.bounds.width, title.intrinsicContentSize.width)
      panel.contentViewController = nil
    }
  }

  func testFieldEditorHandlesHierarchyWithQueryAndPreservesModifiedTextEditing() async {
    await MainActor.run {
      let session = SearchSession()
      session.replaceWindows(with: [
        WindowItem(processIdentifier: 0, applicationName: "Editor", title: "First"),
        WindowItem(processIdentifier: 0, applicationName: "Editor", title: "Second"),
      ])
      let controller = SearchPanelViewController(session: session)
      _ = controller.view
      controller.setPrimary(true)
      let search = controller.view.subviews.compactMap { $0 as? NSSearchField }.first!
      search.stringValue = "edit"
      let editor = NSTextView()
      let parent = session.entries[0]
      session.selectNode(id: parent.children[0].id)
      // Non-empty query keeps ←/→ for text caret movement; empty query collapses/expands groups.
      editor.string = "edit"
      XCTAssertFalse(
        controller.control(
          search, textView: editor,
          doCommandBy: #selector(NSResponder.moveLeft(_:))))
      XCTAssertTrue(session.isExpanded(parent))
      editor.string = ""
      search.stringValue = ""
      XCTAssertTrue(
        controller.control(
          search, textView: editor,
          doCommandBy: #selector(NSResponder.moveLeft(_:))))
      XCTAssertFalse(session.isExpanded(parent))
      XCTAssertEqual(session.selectedNodeID, parent.id)
      XCTAssertTrue(
        controller.control(
          search, textView: editor,
          doCommandBy: #selector(NSResponder.moveRight(_:))))
      XCTAssertTrue(session.isExpanded(parent))
      XCTAssertEqual(session.selectedNodeID, parent.id)
      for command in [
        #selector(NSResponder.moveWordLeft(_:)),
        #selector(NSResponder.moveWordRight(_:)),
        #selector(NSResponder.moveLeftAndModifySelection(_:)),
        #selector(NSResponder.moveRightAndModifySelection(_:)),
      ] {
        XCTAssertFalse(controller.control(search, textView: editor, doCommandBy: command))
      }
      editor.setMarkedText(
        "拼", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertFalse(
        controller.control(
          search, textView: editor, doCommandBy: #selector(NSResponder.moveLeft(_:))))
      XCTAssertTrue(session.isExpanded(parent))
      editor.unmarkText()
      let selected = session.selectedNodeID
      XCTAssertTrue(
        controller.control(
          search, textView: editor,
          doCommandBy: #selector(NSResponder.moveDown(_:))))
      XCTAssertNotEqual(session.selectedNodeID, selected)
      var cancelled = false
      controller.onCancel = { cancelled = true }
      XCTAssertTrue(
        controller.control(
          search, textView: editor,
          doCommandBy: #selector(NSResponder.cancelOperation(_:))))
      XCTAssertTrue(cancelled)
    }
  }

  @MainActor
  func testTabAndShiftTabCycleSubFiltersAndKeepSearchFocus() async throws {
    let session = SearchSession()
    session.replaceWindows(
      with: [
        WindowItem(processIdentifier: 10, applicationName: "Editor", title: "First"),
        WindowItem(processIdentifier: 10, applicationName: "Editor", title: "Second"),
      ])
    let controller = SearchPanelViewController(
      session: session,
      modeSwitchShortcut: { .defaultModeSwitch })
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.onScopeShortcut = { [weak controller] in controller?.handleScopeShortcut($0) ?? false }
    panel.onBacktab = { [weak controller] in controller?.handleBacktab($0) ?? false }
    defer {
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    controller.view.layoutSubtreeIfNeeded()
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    await drainScheduledRendering()

    XCTAssertTrue(panel.makeFirstResponder(search))
    let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)
    editor.keyDown(with: try keyEvent("\t", code: 48, in: panel))
    await drainScheduledRendering()
    XCTAssertEqual(session.effectiveScope, .windows)
    XCTAssertTrue(panel.firstResponder === search.currentEditor())

    XCTAssertTrue(panel.makeFirstResponder(outline))
    outline.keyDown(with: try keyEvent("\t", code: 48, in: panel))
    await drainScheduledRendering()
    XCTAssertEqual(session.effectiveScope, .tabs)
    XCTAssertTrue(panel.firstResponder === search.currentEditor())

    panel.sendEvent(
      try keyEvent(
        "\u{19}", code: 48, modifiers: .shift, ignoringModifiers: "\t", in: panel))
    await drainScheduledRendering()
    XCTAssertEqual(session.effectiveScope, .windows)
    XCTAssertTrue(panel.firstResponder === search.currentEditor())

    XCTAssertTrue(panel.makeFirstResponder(outline))
    panel.sendEvent(
      try keyEvent(
        "\u{19}", code: 48, modifiers: .shift, ignoringModifiers: "\t", in: panel))
    await drainScheduledRendering()
    XCTAssertEqual(session.effectiveScope, .all)
    XCTAssertTrue(panel.firstResponder === search.currentEditor())

    // ⌃Tab toggles to Work Center, and Tab/Shift+Tab cycle WorkScopeFilter
    panel.sendEvent(try keyEvent("\t", code: 48, modifiers: .control, in: panel))
    await drainScheduledRendering()
    XCTAssertTrue(session.isWorkCenterOpen)
    XCTAssertEqual(session.workFilter, .all)

    panel.sendEvent(try keyEvent("\t", code: 48, in: panel))
    await drainScheduledRendering()
    XCTAssertEqual(session.workFilter, .next)
    panel.sendEvent(
      try keyEvent("\u{19}", code: 48, modifiers: .shift, ignoringModifiers: "\t", in: panel))
    await drainScheduledRendering()
    XCTAssertEqual(session.workFilter, .all)
  }

  @MainActor
  func testUnhandledModifiedTabFromListReturnsToSearchWithoutReplayingTheEvent() async throws {
    let session = SearchSession()
    session.replaceWindows(
      with: [
        WindowItem(processIdentifier: 10, applicationName: "Editor", title: "First")
      ])
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.onBacktab = { [weak controller] in controller?.handleBacktab($0) ?? false }
    defer {
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    controller.view.layoutSubtreeIfNeeded()
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    await drainScheduledRendering()

    for modifiers: NSEvent.ModifierFlags in [.option, .command] {
      let event = try keyEvent("\t", code: 48, modifiers: modifiers, in: panel)
      XCTAssertFalse(panel.onBacktab?(event) ?? true)
      XCTAssertTrue(panel.makeFirstResponder(outline))
      outline.keyDown(with: event)
      XCTAssertTrue(panel.firstResponder === search.currentEditor())
      XCTAssertEqual(search.stringValue, "")
    }
  }

  @MainActor
  func testSelectionDoesNotReloadOutlineAndNativeDisclosureSurvivesRendering() async throws {
    let session = SearchSession()
    session.replaceWindows(with: [
      WindowItem(processIdentifier: 0, applicationName: "Editor", title: "First"),
      WindowItem(processIdentifier: 0, applicationName: "Editor", title: "Second"),
    ])
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    defer { panel.contentViewController = nil }
    controller.view.layoutSubtreeIfNeeded()
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    let dataSource = CountingOutlineDataSource(controller: controller)
    outline.dataSource = dataSource
    await drainScheduledRendering()
    var requestedHeights: [CGFloat] = []
    controller.onPreferredHeightChange = { requestedHeights.append($0) }
    let requestsBeforeSelection = dataSource.rootChildRequests
    let parent = try XCTUnwrap(session.entries.first)
    session.selectNode(id: parent.children[1].id)
    await drainScheduledRendering()
    XCTAssertEqual(outline.selectedRow, outline.row(forItem: parent.children[1]))
    XCTAssertEqual(
      dataSource.rootChildRequests, requestsBeforeSelection,
      "Changing selection must not reload result data")
    XCTAssertTrue(requestedHeights.isEmpty, "Changing selection must not resize the panel")

    for _ in 0..<3 {
      outline.collapseItem(parent)
      XCTAssertFalse(session.isExpanded(parent))
      XCTAssertEqual(session.selectedNodeID, parent.id)
      await drainScheduledRendering()
      XCTAssertFalse(outline.isItemExpanded(parent))
      XCTAssertEqual(outline.selectedRow, outline.row(forItem: parent))
      outline.expandItem(parent)
      XCTAssertTrue(session.isExpanded(parent))
      await drainScheduledRendering()
      XCTAssertTrue(outline.isItemExpanded(parent))
      XCTAssertEqual(session.selectedNodeID, parent.id)
    }
  }

  @MainActor
  func testControlQClosesFromSearchAndListWhilePlainQRemainsText() async throws {
    let session = SearchSession()
    session.replaceWindows(with: [
      WindowItem(processIdentifier: 0, applicationName: "Editor", title: "Quick First"),
      WindowItem(processIdentifier: 0, applicationName: "Editor", title: "Quick Second"),
    ])
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.onCloseShortcut = { [weak controller] in controller?.handleCloseShortcut($0) ?? false }
    panel.contentViewController = controller
    defer {
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    controller.view.layoutSubtreeIfNeeded()
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    var closed: [WindowSearchNode] = []
    controller.onCloseSelection = { closed.append($0) }
    XCTAssertTrue(panel.makeFirstResponder(search))
    let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)
    editor.keyDown(with: try keyEvent("q", code: 12, in: panel))
    XCTAssertEqual(search.stringValue, "q")
    XCTAssertTrue(closed.isEmpty)
    await drainScheduledRendering()
    let application = try XCTUnwrap(session.selectedNode)

    // Control-Q can arrive as the translated control character before native text editing.
    let translatedShortcut = try keyEvent("\u{11}", code: 12, modifiers: .control, in: panel)
    panel.sendEvent(translatedShortcut)
    XCTAssertEqual(closed.count, 1)
    XCTAssertTrue(closed[0] === application)
    XCTAssertTrue(panel.firstResponder === editor)
    XCTAssertEqual(search.stringValue, "q", "The close command must not alter query text")
    XCTAssertTrue(
      panel.performKeyEquivalent(with: try keyEvent("q", code: 12, modifiers: .control, in: panel)))
    XCTAssertEqual(closed.count, 2, "Key-equivalent dispatch must invoke the callback once")

    editor.keyDown(with: try keyEvent("\u{F701}", code: 125, in: panel))
    XCTAssertTrue(panel.firstResponder === outline)
    let selected = try XCTUnwrap(session.selectedNode)
    XCTAssertFalse(selected.isApplication)
    outline.keyDown(with: try keyEvent("q", code: 12, modifiers: .control, in: panel))
    XCTAssertEqual(closed.count, 3)
    XCTAssertTrue(closed[2] === selected)
    XCTAssertTrue(
      controller.view.subviews.compactMap { $0 as? NSTextField }
        .contains { $0.stringValue.contains("Ctrl+Q 关闭窗口") })

    for modifiers: NSEvent.ModifierFlags in [
      .command, .option, .shift, [.control, .command], [.control, .option], [.control, .shift],
    ] {
      XCTAssertTrue(panel.makeFirstResponder(outline))
      outline.keyDown(with: try keyEvent("q", code: 12, modifiers: modifiers, in: panel))
      session.updateQuery("q")
    }
    XCTAssertEqual(closed.count, 3, "Only the exact Control modifier may close a selection")
    XCTAssertTrue(panel.makeFirstResponder(outline))
    outline.keyDown(
      with: try keyEvent("q", code: 12, modifiers: .control, repeatKey: true, in: panel))
    XCTAssertEqual(closed.count, 3)
    outline.keyDown(with: try keyEvent("Q", code: 12, modifiers: [.control, .capsLock], in: panel))
    XCTAssertEqual(closed.count, 4)

    controller.setPrimary(false)
    panel.sendEvent(translatedShortcut)
    XCTAssertEqual(closed.count, 4)
    controller.setPrimary(true)
    XCTAssertTrue(panel.makeFirstResponder(outline))
    outline.keyDown(with: try keyEvent("q", code: 12, in: panel))
    XCTAssertTrue(panel.firstResponder === search.currentEditor())
    XCTAssertTrue(search.stringValue.contains("q"), "Plain Q on the list resumes text editing")
    XCTAssertEqual(closed.count, 4)
    XCTAssertTrue(panel.makeFirstResponder(outline))
    let selectionBeforeDown = session.selectedNodeID
    outline.keyDown(with: try keyEvent("", code: 125, in: panel))
    XCTAssertNotEqual(session.selectedNodeID, selectionBeforeDown)
    XCTAssertTrue(panel.firstResponder === outline)

    let unrelatedEditor = NSTextView(frame: .zero)
    controller.view.addSubview(unrelatedEditor)
    XCTAssertTrue(panel.makeFirstResponder(unrelatedEditor))
    XCTAssertFalse(controller.handleCloseShortcut(translatedShortcut))
    let otherPanel = SearchPanel(
      contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    XCTAssertFalse(
      controller.handleCloseShortcut(
        try keyEvent("q", code: 12, modifiers: .control, in: otherPanel)))
    XCTAssertEqual(closed.count, 4)
  }

  @MainActor
  func testComposingSearchTextDoesNotTransferFocusToList() throws {
    let session = SearchSession()
    session.replaceWindows(with: [
      WindowItem(processIdentifier: 0, applicationName: "Editor", title: "First")
    ])
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    defer {
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    XCTAssertTrue(panel.makeFirstResponder(search))
    let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)
    editor.setMarkedText(
      "拼", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(
      controller.control(
        search, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
    XCTAssertTrue(panel.firstResponder === editor)
  }

  @MainActor
  func testHoverSelectsApplicationAndWindowWithoutActivationOrStealingSearchEditing() async throws {
    let session = SearchSession()
    let windows = ["First", "Second"].map {
      WindowItem(processIdentifier: 0, applicationName: "Editor", title: $0)
    }
    session.replaceWindows(with: windows)
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: -10_000, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.setContentSize(NSSize(width: 640, height: 300))
    panel.onCloseShortcut = { [weak controller] in controller?.handleCloseShortcut($0) ?? false }
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    panel.orderFront(nil)
    controller.view.layoutSubtreeIfNeeded()
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    outline.updateTrackingAreas()
    XCTAssertTrue(
      outline.trackingAreas.contains {
        $0.options.contains([.mouseMoved, .activeAlways, .inVisibleRect])
      })
    XCTAssertTrue(panel.makeFirstResponder(search))
    let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)
    var activated = false
    var closed: WindowSearchNode?
    controller.onActivateWindow = { _ in activated = true }
    controller.onCloseSelection = { closed = $0 }
    let application = try XCTUnwrap(session.entries.first)
    session.selectNode(id: application.children[0].id)
    outline.mouseMoved(
      with: try hoverEvent(
        at: NSPoint(x: 100, y: outline.rect(ofRow: 0).midY), outline: outline, panel: panel))
    XCTAssertEqual(session.selectedNodeID, application.id)
    let childRow = outline.row(forItem: application.children[1])
    let childPoint = NSPoint(x: 100, y: outline.rect(ofRow: childRow).midY)
    let childEvent = try hoverEvent(at: childPoint, outline: outline, panel: panel)
    outline.mouseMoved(with: childEvent)
    XCTAssertEqual(session.selectedNodeID, application.children[1].id)
    XCTAssertTrue(panel.firstResponder === editor)
    panel.sendEvent(try keyEvent("q", code: 12, modifiers: .control, in: panel))
    XCTAssertTrue(closed === application.children[1])
    XCTAssertFalse(activated)

    let blankPoint = outline.convert(
      NSPoint(x: 100, y: scroll.contentView.bounds.maxY - 2), from: scroll.contentView)
    XCTAssertEqual(outline.row(at: blankPoint), -1)
    outline.mouseMoved(with: try hoverEvent(at: blankPoint, outline: outline, panel: panel))
    XCTAssertEqual(session.selectedNodeID, application.children[1].id)
    // Record the child location, then navigate with the keyboard while the pointer stays there.
    outline.mouseMoved(with: childEvent)
    outline.keyDown(with: try keyEvent("\u{F701}", code: 125, in: panel))
    XCTAssertEqual(session.selectedNodeID, application.id)
    await drainScheduledRendering()
    outline.updateTrackingAreas()
    session.replaceWindows(with: windows)
    await drainScheduledRendering()
    outline.mouseMoved(with: childEvent)
    XCTAssertEqual(
      session.selectedNodeID, application.id,
      "A stationary pointer must not override keyboard selection after layout or refresh")
    outline.mouseMoved(
      with: try hoverEvent(
        at: NSPoint(x: childPoint.x + 1, y: childPoint.y), outline: outline, panel: panel))
    XCTAssertEqual(session.selectedNodeID, application.children[1].id)
    XCTAssertFalse(activated)
  }

  @MainActor
  func testSecondaryHoverPromotesBeforeSelectingAndDoesNotRevealPartialRow() async throws {
    let session = SearchSession()
    session.replaceWindows(
      with: (0..<30).map {
        WindowItem(
          processIdentifier: pid_t($0 / 3), applicationName: "App \($0 / 3)", title: "Window \($0)")
      })
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: -10_000, y: 0, width: 640, height: 250),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.setContentSize(NSSize(width: 640, height: 250))
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    panel.orderFront(nil)
    controller.view.layoutSubtreeIfNeeded()
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    let targetRow = 12
    let rowRect = outline.rect(ofRow: targetRow)
    scroll.contentView.scroll(
      to: NSPoint(
        x: 0, y: rowRect.maxY - scroll.contentView.bounds.height - 8))
    let boundsBeforeHover = scroll.contentView.bounds
    let point = NSPoint(x: 100, y: boundsBeforeHover.maxY - 2)
    let hoveredRow = outline.row(at: point)
    let hoveredNode = try XCTUnwrap(outline.item(atRow: hoveredRow) as? WindowSearchNode)
    XCTAssertGreaterThan(outline.rect(ofRow: hoveredRow).maxY, boundsBeforeHover.maxY)
    let previousSelection = session.selectedNodeID
    var promotions = 0
    controller.onRequestPrimary = {
      promotions += 1
      XCTAssertEqual(session.selectedNodeID, previousSelection)
      controller.setPrimary(true)
      panel.makeFirstResponder(search)
    }
    outline.mouseMoved(with: try hoverEvent(at: point, outline: outline, panel: panel))
    XCTAssertEqual(promotions, 1)
    XCTAssertEqual(session.selectedNodeID, hoveredNode.id)
    XCTAssertTrue(panel.firstResponder === search.currentEditor())
    await drainScheduledRendering()
    XCTAssertEqual(
      scroll.contentView.bounds, boundsBeforeHover,
      "Hovering a partially visible row must not scroll it into view")

    outline.keyDown(with: try keyEvent("\u{F701}", code: 125, in: panel))
    await drainScheduledRendering()
    let selectedRow = outline.selectedRow
    XCTAssertTrue(
      scroll.contentView.bounds.contains(outline.rect(ofRow: selectedRow)),
      "Keyboard navigation must reveal row \(outline.rect(ofRow: selectedRow)) in \(scroll.contentView.bounds)"
    )
    XCTAssertEqual(promotions, 1)
  }

  @MainActor
  func testBackgroundRefreshKeepsScrollPositionWhileBrowsingResults() async throws {
    let windows = (0..<40).map { index in
      WindowItem(
        processIdentifier: pid_t(index + 10),
        applicationName: "App \(index)",
        title: "Window \(index)")
    }
    let session = SearchSession()
    session.replaceWindows(with: windows)
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.setContentSize(NSSize(width: 640, height: 300))
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    panel.orderFront(nil)
    controller.view.layoutSubtreeIfNeeded()
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    await drainScheduledRendering()

    let targetRow = 24
    scroll.contentView.scroll(to: NSPoint(x: 0, y: outline.rect(ofRow: targetRow).minY))
    scroll.reflectScrolledClipView(scroll.contentView)
    let browsedOrigin = scroll.contentView.bounds.origin
    XCTAssertGreaterThan(browsedOrigin.y, 0)

    session.replaceWindows(with: windows)
    await drainScheduledRendering()

    XCTAssertEqual(
      scroll.contentView.bounds.origin.y, browsedOrigin.y, accuracy: 0.5,
      "Background refreshes must not scroll away from results the user is browsing")
    XCTAssertEqual(session.selectedNodeID, .window(windows[0].id))
  }

  @MainActor
  func testLongFooterNoticeTruncatesWithoutExpandingPanelWidth() async throws {
    let session = SearchSession()
    session.replaceWindows(with: [
      WindowItem(processIdentifier: 1, applicationName: "Safari", title: "Docs")
    ])
    let controller = SearchPanelViewController(session: session, recordSearchHint: { false })
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.setContentSize(NSSize(width: 640, height: 300))
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    panel.orderFront(nil)
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()

    session.replaceWork(
      [], warning: "", information: "Bosun · 7 项按旧任务规则兼容归属")
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()
    XCTAssertFalse(
      controller.view.subviews.compactMap { $0 as? NSTextField }
        .contains { !$0.isHidden && $0.stringValue.contains("兼容归属") })

    let coverage =
      "Codex：仅本机桌面端顶层、非归档会话\nBosun：仅本机可读台账中按负责人规则归属本人的非删除任务；4 项按旧任务规则兼容归属"
    session.replaceWorkHistory([], warning: "", coverage: coverage)
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()
    let summaryLabel = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSTextField }
        .first { !$0.isHidden && $0.stringValue == "历史仅检索本机可读元数据" })
    XCTAssertEqual(panel.frame.width, 640, accuracy: 0.5)
    XCTAssertTrue(summaryLabel.toolTip?.contains("Bosun · 7 项按旧任务规则兼容归属") == true)
    XCTAssertTrue(summaryLabel.toolTip?.contains("Codex：仅本机桌面端顶层、非归档会话") == true)

    let longWarning = String(repeating: "来源异常提示文本，", count: 16) + "结尾标记"
    session.replaceWork([], warning: longWarning, information: "")
    session.replaceWorkHistory([], warning: longWarning, coverage: coverage)
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()
    let warningLabel = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSTextField }
        .first { !$0.isHidden && $0.stringValue.contains("来源异常提示文本") })
    let permissionButton = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSButton }
        .first { $0.title == "授予窗口权限" })
    XCTAssertTrue(permissionButton.isHidden)
    XCTAssertEqual(panel.frame.width, 640, accuracy: 0.5)
    XCTAssertEqual(
      warningLabel.alignmentRect(forFrame: warningLabel.frame).maxX,
      controller.view.bounds.width - 20, accuracy: 0.5)

    session.requireAccessibilityPermission()
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()
    XCTAssertFalse(permissionButton.isHidden)
    XCTAssertEqual(panel.frame.width, 640, accuracy: 0.5)
    XCTAssertLessThanOrEqual(
      warningLabel.alignmentRect(forFrame: warningLabel.frame).maxX,
      permissionButton.alignmentRect(forFrame: permissionButton.frame).minX - 7.5)
  }

  @MainActor
  func testSearchFieldHandlesStandardEditShortcutsWithoutActiveMainMenu() async throws {
    let pasteboard = NSPasteboard.general
    let savedItems: [[NSPasteboard.PasteboardType: Data]] = (pasteboard.pasteboardItems ?? []).map {
      item in
      var dataByType: [NSPasteboard.PasteboardType: Data] = [:]
      for type in item.types {
        if let data = item.data(forType: type) {
          dataByType[type] = data
        }
      }
      return dataByType
    }
    defer {
      pasteboard.clearContents()
      let restored = savedItems.map { dataByType -> NSPasteboardItem in
        let item = NSPasteboardItem()
        for (type, data) in dataByType {
          item.setData(data, forType: type)
        }
        return item
      }
      if !restored.isEmpty {
        pasteboard.writeObjects(restored)
      }
    }

    let session = SearchSession()
    let controller = SearchPanelViewController(session: session)
    let panel = SearchPanel(
      contentRect: NSRect(x: -10_000, y: 0, width: 640, height: 300),
      styleMask: SearchPanel.overlayStyleMask,
      backing: .buffered,
      defer: false
    )
    panel.contentViewController = controller
    panel.setContentSize(NSSize(width: 640, height: 300))
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    panel.orderFront(nil)
    controller.focusSearchField()
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()

    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    XCTAssertTrue(panel.makeFirstResponder(search))
    let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)

    pasteboard.clearContents()
    pasteboard.setString("hello world", forType: .string)

    XCTAssertTrue(
      panel.performKeyEquivalent(
        with: try keyEvent("v", code: 9, modifiers: .command, in: panel)))
    XCTAssertEqual(search.stringValue, "hello world")
    XCTAssertEqual(session.query, "hello world")
    await drainScheduledRendering()

    XCTAssertTrue(
      panel.performKeyEquivalent(
        with: try keyEvent("a", code: 0, modifiers: .command, in: panel)))
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 11))

    pasteboard.clearContents()
    pasteboard.setString("", forType: .string)
    XCTAssertTrue(
      panel.performKeyEquivalent(
        with: try keyEvent("c", code: 8, modifiers: .command, in: panel)))
    XCTAssertEqual(pasteboard.string(forType: .string), "hello world")

    XCTAssertTrue(
      panel.performKeyEquivalent(
        with: try keyEvent("x", code: 7, modifiers: .command, in: panel)))
    XCTAssertEqual(search.stringValue, "")
    XCTAssertEqual(session.query, "")
    XCTAssertEqual(pasteboard.string(forType: .string), "hello world")
    await drainScheduledRendering()

    XCTAssertTrue(
      panel.performKeyEquivalent(
        with: try keyEvent("z", code: 6, modifiers: .command, in: panel)))
    XCTAssertEqual(search.stringValue, "hello world")
    XCTAssertEqual(session.query, "hello world")

    XCTAssertTrue(
      panel.performKeyEquivalent(
        with: try keyEvent("Z", code: 6, modifiers: [.command, .shift], ignoringModifiers: "z", in: panel)))
    XCTAssertEqual(search.stringValue, "")
    XCTAssertEqual(session.query, "")
  }

  @MainActor
  func testSchemeCNavigationStackAndUnifiedShortcutGrammar() async throws {
    let session = SearchSession()
    session.replaceWindows(with: [
      WindowItem(processIdentifier: 10, applicationName: "Editor", title: "Alpha"),
      WindowItem(processIdentifier: 11, applicationName: "Terminal", title: "Beta"),
    ])
    session.replaceWork([
      WorkItem(source: .codex, id: "s1", project: "p", title: "Wait", status: .waiting, updated: Date()),
      WorkItem(source: .bosun, id: "t1", project: "p", title: "Review", status: .review, updated: Date()),
    ])
    let controller = SearchPanelViewController(
      session: session,
      recordSearchHint: { false },
      modeSwitchShortcut: { .defaultModeSwitch })
    let panel = SearchPanel(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
      styleMask: SearchPanel.overlayStyleMask, backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.onScopeShortcut = { [weak controller] in controller?.handleScopeShortcut($0) ?? false }
    panel.onBacktab = { [weak controller] in controller?.handleBacktab($0) ?? false }
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    var cancelCount = 0
    controller.onCancel = { cancelCount += 1 }
    controller.setPrimary(true)
    panel.orderFront(nil)
    await drainScheduledRendering()

    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    XCTAssertTrue(panel.makeFirstResponder(search))
    let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)

    // ⇧⌘] and Tab/Shift+Tab cycle top-level scopes cleanly; Esc closes immediately
    panel.sendEvent(
      try keyEvent("]", code: 30, modifiers: [.command, .shift], ignoringModifiers: "]", in: panel))
    XCTAssertEqual(session.effectiveScope, .windows)
    XCTAssertTrue(
      controller.control(
        search, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    XCTAssertEqual(cancelCount, 1)

    panel.sendEvent(try keyEvent("\t", code: 48, in: panel))
    XCTAssertEqual(session.effectiveScope, .tabs)
    panel.sendEvent(
      try keyEvent("\u{19}", code: 48, modifiers: .shift, ignoringModifiers: "\t", in: panel))
    XCTAssertEqual(session.effectiveScope, .windows)

    // Configurable modeSwitch (⌃Tab) switches to Work Center; ⇧⌘]/Tab cycle WorkScopeFilter; ⌘1–6 select filters
    panel.sendEvent(try keyEvent("\t", code: 48, modifiers: .control, in: panel))
    XCTAssertTrue(session.isWorkCenterOpen)
    XCTAssertEqual(session.workFilter, .all)

    panel.sendEvent(
      try keyEvent("]", code: 30, modifiers: [.command, .shift], ignoringModifiers: "]", in: panel))
    XCTAssertEqual(session.workFilter, .next)
    panel.sendEvent(
      try keyEvent("[", code: 33, modifiers: [.command, .shift], ignoringModifiers: "[", in: panel))
    XCTAssertEqual(session.workFilter, .all)

    panel.sendEvent(
      try keyEvent("2", code: 19, modifiers: .command, ignoringModifiers: "2", in: panel))
    XCTAssertEqual(session.workFilter, .next)

    // IME protection blocks shortcuts during composition
    editor.setMarkedText(
      "拼", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    panel.sendEvent(try keyEvent("\t", code: 48, modifiers: .control, in: panel))
    XCTAssertTrue(session.isWorkCenterOpen)
    panel.sendEvent(try keyEvent("\t", code: 48, in: panel))
    XCTAssertEqual(session.workFilter, .next)
    editor.unmarkText()

    // Esc inside Work Center closes the overlay directly without popping mode
    XCTAssertTrue(
      controller.control(
        search, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    XCTAssertTrue(session.isWorkCenterOpen)
    XCTAssertEqual(cancelCount, 2)

    // Empty Backspace does not leave Work Center, and ⌘⌫ clears query while staying in Work Center
    search.stringValue = "Wait"
    editor.string = "Wait"
    session.updateQuery("Wait")
    XCTAssertFalse(
      controller.control(
        search, textView: editor, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
    XCTAssertTrue(session.isWorkCenterOpen)

    panel.sendEvent(
      try keyEvent("\u{7f}", code: 51, modifiers: .command, ignoringModifiers: "\u{7f}", in: panel))
    XCTAssertTrue(session.isWorkCenterOpen)
    XCTAssertEqual(session.query, "")
    XCTAssertEqual(session.workFilter, .next)

    XCTAssertFalse(
      controller.control(
        search, textView: editor, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
    XCTAssertTrue(session.isWorkCenterOpen)

    // ⌃Tab returns to Switcher and restores its remembered sub-filter (.windows)
    panel.sendEvent(try keyEvent("\t", code: 48, modifiers: .control, in: panel))
    XCTAssertFalse(session.isWorkCenterOpen)
    XCTAssertEqual(session.effectiveScope, .windows)

    // ⌃N / ⌃P navigate list selection
    let firstID = session.selectedNodeID
    panel.sendEvent(
      try keyEvent("n", code: 45, modifiers: .control, ignoringModifiers: "n", in: panel))
    XCTAssertNotEqual(session.selectedNodeID, firstID)
    panel.sendEvent(
      try keyEvent("p", code: 35, modifiers: .control, ignoringModifiers: "p", in: panel))
    XCTAssertEqual(session.selectedNodeID, firstID)
  }

  @MainActor
  func testModeSwitchKeepsSearchFieldXStableAndLocalizesWorkMetadataAndFooter() async throws {
    let home = NSHomeDirectory()
    let encodedWorkspace = "file://\(home)/my%20project"
    let session = SearchSession()
    session.replaceWindows(
      with: (0..<16).map { index in
        WindowItem(
          processIdentifier: pid_t(index + 10),
          applicationName: "App \(index)",
          title: "Window \(index)")
      })
    session.replaceSites(with: [
      SiteItem(title: "Example Docs", url: "https://example.com/docs", source: .user)
    ])
    session.replaceWork([
      WorkItem(
        source: .codex,
        id: "w1",
        project: "winnow",
        title: "检查路径与时间",
        status: .waiting,
        updated: Date().addingTimeInterval(-120),
        workspaces: [encodedWorkspace])
    ])
    let controller = SearchPanelViewController(
      session: session,
      recordSearchHint: { false },
      modeSwitchShortcut: { .defaultModeSwitch })
    let panel = SearchPanel(
      contentRect: NSRect(x: -10_000, y: 0, width: 640, height: 280),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.setContentSize(NSSize(width: 640, height: 280))
    defer {
      panel.orderOut(nil)
      panel.makeFirstResponder(nil)
      panel.contentViewController = nil
    }
    controller.setPrimary(true)
    panel.orderFront(nil)
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()

    func findButton(id: String, in view: NSView) -> NSButton? {
      if let button = view as? NSButton, button.identifier?.rawValue == id { return button }
      return view.subviews.lazy.compactMap { findButton(id: id, in: $0) }.first
    }

    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    let workModeButton = try XCTUnwrap(findButton(id: "mode.workCenter", in: controller.view))
    let searchXSwitcher = search.frame.minX
    let workButtonTitleSwitcher = workModeButton.attributedTitle.string
    XCTAssertEqual(workButtonTitleSwitcher, "工作 1")

    // Empty tabs scope pill should use readable 0.68 alpha
    let tabsScopeButton = try XCTUnwrap(findButton(id: "scope.tabs", in: controller.view))
    XCTAssertEqual(tabsScopeButton.alphaValue, 0.68, accuracy: 0.01)

    // Overflowing results should show bottom fade mask at top and remove it at bottom
    session.setScope(.windows)
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
    scroll.reflectScrolledClipView(scroll.contentView)
    controller.view.layoutSubtreeIfNeeded()
    XCTAssertGreaterThan(outline.bounds.height, scroll.contentView.bounds.height)
    XCTAssertNotNil(
      scroll.contentView.layer?.mask,
      "Expected bottom fade mask: clipLayer=\(String(describing: scroll.contentView.layer)) visible=\(scroll.contentView.bounds) doc=\(outline.bounds) isFlipped=\(outline.isFlipped)"
    )
    let bottomY = max(0, outline.bounds.maxY - scroll.contentView.bounds.height)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: bottomY))
    scroll.reflectScrolledClipView(scroll.contentView)
    controller.view.layoutSubtreeIfNeeded()
    XCTAssertNil(scroll.contentView.layer?.mask)

    // Selecting a site (no closeAction) must not leave an 8-space gap in footer hints
    session.setScope(.sites)
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()
    let siteFooter = try XCTUnwrap(
      controller.view.subviews.compactMap { $0 as? NSTextField }
        .first { $0.stringValue.contains("↵ 打开") && !$0.isHidden })
    XCTAssertFalse(siteFooter.stringValue.contains("        "))
    XCTAssertTrue(siteFooter.stringValue.contains("esc 关闭"))

    // Switch to Work Center mode and verify Δx = 0 and count preserved
    session.setMode(.workCenter, preserveQuery: false)
    await drainScheduledRendering()
    controller.view.layoutSubtreeIfNeeded()
    XCTAssertEqual(workModeButton.attributedTitle.string, "工作 1")
    XCTAssertEqual(search.frame.minX, searchXSwitcher, accuracy: 0.01)

    // Verify work row decodes file:// URL, abbreviates home directory to ~, and formats Chinese relative time
    func allLabels(in view: NSView) -> [NSTextField] {
      view.subviews.compactMap { $0 as? NSTextField }
        + view.subviews.flatMap { allLabels(in: $0) }
    }
    var workRowTexts: [String] = []
    for row in 0..<outline.numberOfRows {
      if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) {
        workRowTexts += allLabels(in: cell).map(\.stringValue)
      }
    }
    let detailText = workRowTexts.joined(separator: " ")
    XCTAssertFalse(detailText.contains("file://"), "Got: \(detailText)")
    XCTAssertTrue(detailText.contains("~/my project"), "Got: \(detailText)")
    XCTAssertTrue(detailText.contains("2 分钟前"), "Got: \(detailText)")
  }

  @MainActor
  private func hoverEvent(at point: NSPoint, outline: NSOutlineView, panel: NSPanel) throws
    -> NSEvent
  {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: outline.convert(point, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
        context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
  }

  @MainActor
  private func keyEvent(
    _ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [],
    ignoringModifiers: String? = nil, repeatKey: Bool = false, in panel: NSPanel
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
        context: nil, characters: characters,
        charactersIgnoringModifiers: ignoringModifiers ?? characters,
        isARepeat: repeatKey, keyCode: code))
  }

  @MainActor
  private func drainScheduledRendering() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}

@MainActor
private final class CountingOutlineDataSource: NSObject, NSOutlineViewDataSource {
  let controller: SearchPanelViewController
  private(set) var rootChildRequests = 0

  init(controller: SearchPanelViewController) {
    self.controller = controller
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    if item == nil { rootChildRequests += 1 }
    return controller.outlineView(outlineView, numberOfChildrenOfItem: item)
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    controller.outlineView(outlineView, child: index, ofItem: item)
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
    controller.outlineView(outlineView, isItemExpandable: item)
  }
}
