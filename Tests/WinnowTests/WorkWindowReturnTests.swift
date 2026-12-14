import AppKit
import ApplicationServices
import XCTest

@testable import Winnow

@MainActor
final class WorkWindowReturnTests: XCTestCase {
  func testSameApplicationWindowsWithSameTitleReturnByIdentityAfterRediscovery() async {
    let original = window(1)
    let other = window(2)
    let refreshed = window(1, frame: CGRect(x: 2200, y: 80, width: 600, height: 500))
    let origin = target(original)
    var discovered = 0
    var activated: WindowItem?
    var focused: WindowItem? = other
    let restorer = WorkWindowReturn(
      isOriginalApplication: { _ in true },
      discover: {
        discovered += 1
        return [other, refreshed]
      },
      activateWindow: {
        activated = $0
        focused = $0
      },
      activateApplication: { _ in
        XCTFail("身份匹配不应降级")
        return true
      },
      focusedWindow: { focused }, waitForFocus: {})
    let result = await restorer.restore(origin)
    XCTAssertEqual(result, .restored)
    XCTAssertEqual(discovered, 1)
    XCTAssertEqual(activated?.identity, original.identity)
    XCTAssertEqual(activated?.frame, refreshed.frame)
  }

  func testClosedOriginalNeverSelectsSameTitleNeighborAndExplainsFallback() async {
    let origin = target(window(1))
    var appActivations = 0
    let restorer = WorkWindowReturn(
      isOriginalApplication: { _ in true }, discover: { [self.window(2)] },
      activateWindow: { _ in XCTFail("不能按同名窗口猜测") },
      activateApplication: { _ in
        appActivations += 1
        return true
      },
      focusedWindow: { nil }, waitForFocus: {})
    let result = await restorer.restore(origin)
    XCTAssertEqual(result, .applicationOnly)
    XCTAssertEqual(appActivations, 1)
    XCTAssertTrue(result.message.contains("已关闭"))
  }

  func testSilentApplicationFallbackDoesNotReportOriginalWindowRestored() async {
    let original = window(1)
    let neighbor = window(2)
    var focusReads = 0
    let restorer = WorkWindowReturn(
      isOriginalApplication: { _ in true }, discover: { [original, neighbor] },
      activateWindow: { _ in /* activator silently falls back to the application */ },
      activateApplication: { _ in true },
      focusedWindow: {
        focusReads += 1
        return neighbor
      }, waitForFocus: {})
    let result = await restorer.restore(target(original))
    XCTAssertEqual(result, .applicationOnly)
    XCTAssertEqual(focusReads, 10)
  }

  func testFocusVerificationAllowsDelayedSpaceSwitch() async {
    let original = window(1)
    let neighbor = window(2)
    var waits = 0
    let restorer = WorkWindowReturn(
      isOriginalApplication: { _ in true }, discover: { [original] },
      activateWindow: { _ in },
      activateApplication: { _ in
        XCTFail()
        return true
      },
      focusedWindow: { waits >= 2 ? original : neighbor }, waitForFocus: { waits += 1 })
    let result = await restorer.restore(target(original))
    XCTAssertEqual(result, .restored)
    XCTAssertEqual(waits, 2)
  }

  func testStaleDiscoveryNeverUsedAsProofThatOriginalStillExists() async {
    let original = window(1)
    let stale = window(1, freshness: .stale(.timedOut))
    let restorer = WorkWindowReturn(
      isOriginalApplication: { _ in true }, discover: { [stale] },
      activateWindow: { _ in XCTFail("过期缓存不能证明窗口存活") },
      activateApplication: { _ in true }, focusedWindow: { original }, waitForFocus: {})
    let result = await restorer.restore(target(original))
    XCTAssertEqual(result, .applicationOnly)
  }

  func testExitedOrReplacedApplicationIsNotActivated() async {
    let restorer = WorkWindowReturn(
      isOriginalApplication: { _ in false },
      discover: {
        XCTFail()
        return []
      },
      activateWindow: { _ in XCTFail() },
      activateApplication: { _ in
        XCTFail()
        return false
      },
      focusedWindow: { nil }, waitForFocus: {})
    let result = await restorer.restore(target(window(1)))
    XCTAssertEqual(result, .applicationEnded)
  }

  func testApplicationExitDuringRediscoveryPreventsActivation() async {
    var alive = true
    let original = window(1)
    let restorer = WorkWindowReturn(
      isOriginalApplication: { _ in alive },
      discover: {
        alive = false
        return [original]
      },
      activateWindow: { _ in XCTFail() },
      activateApplication: { _ in
        XCTFail()
        return false
      },
      focusedWindow: { nil }, waitForFocus: {})
    let result = await restorer.restore(target(original))
    XCTAssertEqual(result, .applicationEnded)
  }

  func testDiscoveryFailureOrMissingCaptureReportsApplicationOnly() async {
    for captured in [window(1), nil] {
      let restorer = WorkWindowReturn(
        isOriginalApplication: { _ in true }, discover: { throw URLError(.timedOut) },
        activateWindow: { _ in XCTFail() }, activateApplication: { _ in true },
        focusedWindow: { nil }, waitForFocus: {})
      let result = await restorer.restore(target(captured))
      XCTAssertEqual(result, .applicationOnly)
    }
  }

  func testActivationFailuresRemainObservable() async {
    let original = window(1)
    let restorer = WorkWindowReturn(
      isOriginalApplication: { _ in true }, discover: { [original] },
      activateWindow: { _ in throw URLError(.cannotOpenFile) },
      activateApplication: { _ in false }, focusedWindow: { nil }, waitForFocus: {})
    let result = await restorer.restore(target(original))
    XCTAssertEqual(result, .unavailable)
  }

  private func target(_ window: WindowItem?) -> WorkNavigationOrigin {
    WorkNavigationOrigin(
      processIdentifier: 42, bundleIdentifier: "test", launchDate: nil, window: window)
  }

  private func window(
    _ id: CGWindowID, frame: CGRect? = nil,
    freshness: WindowDiscoveryFreshness = .fresh
  ) -> WindowItem {
    WindowItem(
      processIdentifier: 42, applicationBundleIdentifier: "test", applicationName: "Test",
      title: "同名窗口", windowServerIdentifier: id, frame: frame,
      identity: .windowServer(processIdentifier: 42, identifier: id), discoveryFreshness: freshness,
      accessibilityReference: AXWindowReference(
        element: AXUIElementCreateApplication(pid_t(100 + id))))
  }
}
