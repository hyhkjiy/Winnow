import AppKit
import XCTest

@testable import Winnow

final class BrowserTabPanelTests: XCTestCase {
  @MainActor
  func testTabRowsExpandRecursivelyAndActivateAndCloseIndependentTab() async throws {
    let frame = CGRect(x: 0, y: 0, width: 900, height: 700)
    let window = WindowItem(
      processIdentifier: 10,
      applicationBundleIdentifier: "com.google.Chrome", applicationName: "Chrome",
      title: "Window title", frame: frame)
    let tab = BrowserTab(
      browserBundleIdentifier: "com.google.Chrome", browserName: "Chrome",
      windowIdentifier: 20, windowTitle: "Window title", title: "Tab title",
      url: "https://example.com/docs", index: 1, nativeIdentifier: "42", windowFrame: frame)
    let session = SearchSession()
    session.replaceWindows(with: [window])
    session.replaceTabs(with: [tab], unavailableBrowsers: ["Safari"])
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
    controller.view.layoutSubtreeIfNeeded()
    let search = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSSearchField }.first)
    let scroll = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
    XCTAssertEqual(outline.numberOfRows, 3)
    let app = try XCTUnwrap(session.entries.first)
    XCTAssertTrue(outline.isItemExpanded(app))
    XCTAssertTrue(outline.isItemExpanded(app.children[0]))
    session.selectNode(id: .tab(tab.id))
    var activatedTabs: [BrowserTab] = []
    var activatedWindows: [WindowItem] = []
    var closedNodes: [WindowSearchNode] = []
    controller.onActivateTab = { activatedTabs.append($0) }
    controller.onActivateWindow = { activatedWindows.append($0) }
    controller.onCloseSelection = { closedNodes.append($0) }
    XCTAssertTrue(
      controller.control(
        search, textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(activatedTabs, [tab])
    XCTAssertTrue(activatedWindows.isEmpty)
    XCTAssertTrue(panel.makeFirstResponder(search))
    let close = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero,
        modifierFlags: .control, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
        characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12))
    XCTAssertTrue(controller.handleCloseShortcut(close))
    XCTAssertEqual(closedNodes.map(\.id), [.tab(tab.id)])
    XCTAssertNil(closedNodes.first?.window)
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    XCTAssertTrue(
      controller.view.subviews.compactMap { $0 as? NSTextField }
        .contains { $0.stringValue.contains("Ctrl+Q Close tab") })
    XCTAssertTrue(
      controller.view.subviews.compactMap { $0 as? NSTextField }
        .contains { $0.stringValue.contains("Tabs unavailable: Safari") && !$0.isHidden })

    outline.collapseItem(app.children[0])
    XCTAssertEqual(session.selectedNodeID, app.children[0].id)
    XCTAssertFalse(session.isExpanded(app.children[0]))
    XCTAssertEqual(outline.numberOfRows, 2)
  }

  @MainActor
  func testUnmatchedBrowserWindowCannotCloseOrActivateAnAXWindow() throws {
    let session = SearchSession()
    session.replaceWindows(with: [])
    let tab = BrowserTab(
      browserBundleIdentifier: "com.google.Chrome", browserName: "Chrome",
      windowIdentifier: 20, windowTitle: "Window", title: "Tab", url: "https://example.com",
      index: 1)
    session.replaceTabs(with: [tab])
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
    let synthetic = try XCTUnwrap(session.entries.first?.children.first)
    session.selectNode(id: synthetic.id)
    var actionCount = 0
    controller.onActivateWindow = { _ in actionCount += 1 }
    controller.onActivateTab = { _ in actionCount += 1 }
    controller.onCloseSelection = { _ in actionCount += 1 }
    XCTAssertTrue(
      controller.control(
        search, textView: NSTextView(),
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertFalse(session.isExpanded(synthetic))
    XCTAssertTrue(panel.makeFirstResponder(search))
    let close = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero,
        modifierFlags: .control, timestamp: 0, windowNumber: panel.windowNumber, context: nil,
        characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12))
    XCTAssertTrue(controller.handleCloseShortcut(close))
    XCTAssertEqual(actionCount, 0)
    let app = try XCTUnwrap(session.entries.first)
    session.selectNode(id: app.id)
    XCTAssertTrue(controller.handleCloseShortcut(close))
    XCTAssertEqual(actionCount, 0, "A script-only browser group cannot quit an unverified process")
  }
}
