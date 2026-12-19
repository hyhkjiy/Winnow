import AppKit
import XCTest

@testable import Winnow

final class OverlayCoordinatorTests: XCTestCase {
  @MainActor
  func testCloseKeepsOverlayAndQueryOpenAndRefreshesToNeighbor() async throws {
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("A display is required") }
    let suite = "OverlayCloseTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = SettingsStore(defaults: defaults)
    settings.requiresCloseConfirmation = false
    let windows = ["Alpha", "Beta", "Gamma"].enumerated().map { index, name in
      WindowItem(processIdentifier: pid_t(index + 10), applicationName: name, title: "Document")
    }
    let initialScan = expectation(description: "initial scan")
    let closingScan = expectation(description: "refresh after close")
    var didClose = false
    var scans = 0
    let session = SearchSession()
    let closer = CloseCommandController(
      settings: settings,
      confirm: { _ in
        XCTFail("Confirmation is disabled")
        return .init(confirmed: false, suppressFutureConfirmation: false)
      },
      perform: { target in
        XCTAssertEqual(target, .window(windows[1]))
        didClose = true
      }, reportError: { _ in XCTFail("Closing should succeed") })
    let coordinator = OverlayCoordinator(
      session: session,
      onDiscoverWindows: {
        scans += 1
        if scans == 1 { initialScan.fulfill() }
        if scans == 2 { closingScan.fulfill() }
        return WindowDiscoveryReport(
          windows: didClose ? [windows[0], windows[2]] : windows,
          unavailableApplicationCount: 0)
      },
      onActivateWindow: { _ in XCTFail("Closing must not activate another window") },
      onRequestAccessibility: {}, closeCommandController: closer)
    defer { coordinator.hide() }
    coordinator.show()
    await fulfillment(of: [initialScan], timeout: 2)
    session.updateQuery("Document")
    session.selectWindow(id: windows[1].id)

    await coordinator.closeSelection(try XCTUnwrap(session.selectedNode))

    XCTAssertTrue(didClose)
    XCTAssertTrue(coordinator.isVisible, "Closing a result must keep the search panel open")
    XCTAssertEqual(session.query, "Document")
    await fulfillment(of: [closingScan], timeout: 2)
    XCTAssertEqual(session.allWindows, [windows[0], windows[2]])
    XCTAssertEqual(session.selectedWindowID, windows[2].id)
    XCTAssertTrue(coordinator.isVisible)
    XCTAssertEqual(session.query, "Document")
  }

  @MainActor
  func testHiddenRefreshWarmsCacheWithoutOpeningPanels() async {
    let fetched = expectation(description: "discovery")
    let item = WindowItem(processIdentifier: 10, applicationName: "Test", title: "Document")
    let coordinator = OverlayCoordinator(
      session: SearchSession(),
      onDiscoverWindows: {
        fetched.fulfill()
        return WindowDiscoveryReport(windows: [item], unavailableApplicationCount: 0)
      },
      onActivateWindow: { _ in }, onRequestAccessibility: {}
    )
    coordinator.refreshWindows()
    await fulfillment(of: [fetched], timeout: 1)
    // Completion publishes the cache in the same main-actor task as discovery.
    await Task.yield()
    XCTAssertEqual(coordinator.cachedWindows, [item])
    XCTAssertFalse(coordinator.isVisible)
  }

  @MainActor
  func testRefreshBurstDoesNotRunConcurrentScans() async {
    let first = expectation(description: "first scan")
    let second = expectation(description: "one trailing scan")
    var completion: CheckedContinuation<WindowDiscoveryReport, Error>?
    var calls = 0
    let coordinator = OverlayCoordinator(
      session: SearchSession(),
      onDiscoverWindows: {
        calls += 1
        if calls == 1 {
          return try await withCheckedThrowingContinuation {
            completion = $0
            first.fulfill()
          }
        }
        second.fulfill()
        return WindowDiscoveryReport(windows: [], unavailableApplicationCount: 0)
      },
      onActivateWindow: { _ in }, onRequestAccessibility: {},
      hiddenRefreshMinimumInterval: 0.01
    )
    coordinator.refreshWindows()
    await fulfillment(of: [first], timeout: 1)
    for _ in 0..<20 { coordinator.refreshWindows() }
    XCTAssertEqual(calls, 1)
    completion?.resume(
      returning: WindowDiscoveryReport(windows: [], unavailableApplicationCount: 0))
    await fulfillment(of: [second], timeout: 2)
    XCTAssertEqual(calls, 2)
  }

  @MainActor
  func testContinuousHiddenEventsRespectMinimumRefreshInterval() async {
    let first = expectation(description: "first scan")
    var calls = 0
    let coordinator = OverlayCoordinator(
      session: SearchSession(),
      onDiscoverWindows: {
        calls += 1
        if calls == 1 {
          first.fulfill()
        }
        return WindowDiscoveryReport(windows: [], unavailableApplicationCount: 0)
      },
      onActivateWindow: { _ in }, onRequestAccessibility: {}
    )

    coordinator.requestRefresh()
    await fulfillment(of: [first], timeout: 1)

    for _ in 0..<20 {
      coordinator.requestRefresh()
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    try? await Task.sleep(nanoseconds: 200_000_000)

    XCTAssertEqual(calls, 1)
    XCTAssertFalse(coordinator.isVisible)
  }

  @MainActor
  func testHiddenRefreshNeverRequestsBrowserAutomation() async {
    let fetched = expectation(description: "windows discovered")
    let coordinator = OverlayCoordinator(
      session: SearchSession(),
      onDiscoverWindows: {
        fetched.fulfill()
        return WindowDiscoveryReport(windows: [], unavailableApplicationCount: 0)
      },
      onActivateWindow: { _ in }, onRequestAccessibility: {},
      onDiscoverTabs: {
        XCTFail("Background refresh must not prompt for browser automation")
        return BrowserTabDiscoveryReport()
      })
    coordinator.refreshWindows()
    coordinator.refreshTabs()
    await fulfillment(of: [fetched], timeout: 1)
  }

  @MainActor
  func testSlowBrowserDoesNotDelayWindowsAndHiddenCompletionDoesNotRestoreResults() async throws {
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("A display is required") }
    let window = WindowItem(processIdentifier: 42, applicationName: "Editor", title: "Document")
    let session = SearchSession()
    let started = expectation(description: "browser discovery started")
    var completion: CheckedContinuation<BrowserTabDiscoveryReport, Never>?
    let coordinator = OverlayCoordinator(
      session: session,
      onDiscoverWindows: {
        WindowDiscoveryReport(windows: [window], unavailableApplicationCount: 0)
      },
      onActivateWindow: { _ in }, onRequestAccessibility: {},
      onDiscoverTabs: {
        await withCheckedContinuation {
          completion = $0
          started.fulfill()
        }
      })
    coordinator.show()
    await fulfillment(of: [started], timeout: 1)
    await Task.yield()
    XCTAssertEqual(session.allWindows, [window])
    XCTAssertEqual(session.contentState, .results)
    coordinator.hide()
    completion?.resume(returning: BrowserTabDiscoveryReport(unavailableBrowsers: ["Safari"]))
    await Task.yield()
    XCTAssertEqual(session.phase, .idle)
    XCTAssertTrue(session.allWindows.isEmpty)
  }

  func testPanelFrameIsFullSizedAndTopCentered() async {
    let frame = await MainActor.run {
      OverlayCoordinator.panelFrame(
        in: NSRect(x: 1440, y: 120, width: 1920, height: 1080)
      )
    }

    XCTAssertEqual(frame.size, NSSize(width: 640, height: 500))
    XCTAssertEqual(frame.midX, 2400)
    XCTAssertEqual(frame.maxY, 1128)
  }

  func testPanelFrameUsesPreferredHeightWithoutMovingTopOrCenter() async {
    let visibleFrame = NSRect(x: 1440, y: 120, width: 1920, height: 1080)
    let defaultFrame = await MainActor.run {
      OverlayCoordinator.panelFrame(in: visibleFrame)
    }
    let resizedFrame = await MainActor.run {
      OverlayCoordinator.panelFrame(in: visibleFrame, preferredHeight: 320)
    }

    XCTAssertEqual(resizedFrame.size, NSSize(width: 640, height: 320))
    XCTAssertEqual(resizedFrame.midX, defaultFrame.midX)
    XCTAssertEqual(resizedFrame.maxY, defaultFrame.maxY)
  }

  func testPanelFrameClampsPreferredHeightToAvailableBounds() async {
    let visibleFrame = NSRect(x: 0, y: 25, width: 640, height: 480)
    let minimumFrame = await MainActor.run {
      OverlayCoordinator.panelFrame(in: visibleFrame, preferredHeight: 100)
    }
    let maximumFrame = await MainActor.run {
      OverlayCoordinator.panelFrame(in: visibleFrame, preferredHeight: 800)
    }

    XCTAssertEqual(minimumFrame.height, 180)
    XCTAssertEqual(maximumFrame.height, 360)
    XCTAssertEqual(minimumFrame.maxY, 433)
    XCTAssertEqual(maximumFrame.maxY, 433)
  }

  func testPanelFrameRespectsSmallVisibleFrameMargins() async {
    let frame = await MainActor.run {
      OverlayCoordinator.panelFrame(
        in: NSRect(x: 0, y: 25, width: 640, height: 480)
      )
    }

    XCTAssertEqual(frame.size, NSSize(width: 560, height: 360))
    XCTAssertEqual(frame.minX, 40)
    XCTAssertEqual(frame.maxY, 433)
  }

  @MainActor
  func testShowUsesNonactivatingPanelsWithoutActivatingApplication() throws {
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("A display is required") }
    let selfPID = ProcessInfo.processInfo.processIdentifier
    let frontmostBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let backgroundWindow = NSWindow(
      contentRect: NSRect(x: -10_000, y: 0, width: 320, height: 200),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    backgroundWindow.isReleasedWhenClosed = false
    backgroundWindow.orderBack(nil)
    defer {
      backgroundWindow.orderOut(nil)
      backgroundWindow.close()
    }

    let coordinator = OverlayCoordinator(
      session: SearchSession(),
      onDiscoverWindows: {
        WindowDiscoveryReport(windows: [], unavailableApplicationCount: 0)
      },
      onActivateWindow: { _ in },
      onRequestAccessibility: {}
    )
    defer { coordinator.hide() }

    coordinator.show()

    XCTAssertFalse(coordinator.visiblePanels.isEmpty)
    for panel in coordinator.visiblePanels {
      XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
      XCTAssertTrue(panel.isFloatingPanel)
      XCTAssertFalse(panel.becomesKeyOnlyIfNeeded)
      XCTAssertTrue(panel.canBecomeKey)
      XCTAssertFalse(panel.canBecomeMain)
      XCTAssertEqual(panel.level, .floating)
    }
    if frontmostBefore != selfPID {
      XCTAssertNotEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, selfPID)
    }
    XCTAssertFalse(backgroundWindow.isKeyWindow)
    XCTAssertFalse(backgroundWindow.isMainWindow)
  }

  @MainActor
  func testPanelBecomingKeyRetriesAfterAccessibilityPermissionRequired() async throws {
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("A display is required") }
    let firstScan = expectation(description: "initial denied scan")
    let retryScan = expectation(description: "retry scan on becomeKey")
    let recovered = WindowItem(processIdentifier: 42, applicationName: "Editor", title: "Doc")
    var scans = 0
    let session = SearchSession()
    let coordinator = OverlayCoordinator(
      session: session,
      onDiscoverWindows: {
        scans += 1
        if scans == 1 {
          firstScan.fulfill()
          throw WindowServiceError.accessibilityPermissionRequired
        }
        retryScan.fulfill()
        return WindowDiscoveryReport(windows: [recovered], unavailableApplicationCount: 0)
      },
      onActivateWindow: { _ in },
      onRequestAccessibility: {}
    )
    defer { coordinator.hide() }

    coordinator.show()
    await fulfillment(of: [firstScan], timeout: 2)
    await Task.yield()
    XCTAssertEqual(session.phase, .accessibilityPermissionRequired)

    let panel = try XCTUnwrap(coordinator.visiblePanels.first)
    panel.onDidBecomeKey?()

    await fulfillment(of: [retryScan], timeout: 2)
    await Task.yield()
    XCTAssertEqual(session.phase, .loaded)
    XCTAssertEqual(session.allWindows, [recovered])
  }

  @MainActor
  func testToggleModesSwitchInPlaceAndHideWhenSameMode() throws {
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("A display is required") }
    let session = SearchSession()
    let coordinator = OverlayCoordinator(
      session: session,
      onDiscoverWindows: { WindowDiscoveryReport(windows: [], unavailableApplicationCount: 0) },
      onActivateWindow: { _ in },
      onRequestAccessibility: {}
    )
    defer { coordinator.hide() }

    coordinator.toggle(mode: .workCenter)
    XCTAssertTrue(coordinator.isVisible)
    XCTAssertEqual(session.activeMode, .workCenter)

    session.updateQuery("w alpha")
    XCTAssertEqual(session.activeMode, .switcher)

    coordinator.toggle(mode: .workCenter)
    XCTAssertTrue(coordinator.isVisible)
    XCTAssertEqual(session.activeMode, .workCenter)
    XCTAssertEqual(session.query, "alpha")

    coordinator.toggle(mode: .switcher)
    XCTAssertTrue(coordinator.isVisible)
    XCTAssertEqual(session.activeMode, .switcher)
    XCTAssertEqual(session.query, "alpha")

    coordinator.toggle(mode: .switcher)
    XCTAssertFalse(coordinator.isVisible)
  }
}
