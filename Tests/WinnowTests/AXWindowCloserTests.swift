import ApplicationServices
import Foundation
import XCTest

@testable import Winnow

final class AXWindowCloserTests: XCTestCase {
  func testCloseUsesExactReferenceOnBackgroundQueue() async throws {
    let client = ClosingClient()
    let window = makeWindow()
    try await AXWindowCloser(client: client).closeWindow(window)
    XCTAssertEqual(client.closedTokens, [window.accessibilityReference!.identityToken])
    XCTAssertFalse(client.performedOnMainThread)
    XCTAssertTrue(client.terminated.isEmpty)
  }

  func testCloseWithoutReferenceDoesNotAct() async {
    let client = ClosingClient()
    await assertFailure(.unavailableWindow) {
      try await AXWindowCloser(client: client).closeWindow(makeWindow(reference: false))
    }
    XCTAssertTrue(client.closedTokens.isEmpty)
  }

  func testCloseRejectsWrongPIDAndBundle() async {
    let wrongPID = ClosingClient()
    wrongPID.referenceOwner = 43
    await assertFailure(.unavailableWindow) {
      try await AXWindowCloser(client: wrongPID).closeWindow(makeWindow())
    }
    XCTAssertTrue(wrongPID.closedTokens.isEmpty)
    let wrongBundle = ClosingClient()
    wrongBundle.bundleIdentifier = "other.app"
    await assertFailure(.applicationChanged) {
      try await AXWindowCloser(client: wrongBundle).closeWindow(makeWindow())
    }
    XCTAssertTrue(wrongBundle.closedTokens.isEmpty)
  }

  func testCloseAllowsMissingBundleWithExactReference() async throws {
    let client = ClosingClient()
    client.bundleIdentifier = nil
    try await AXWindowCloser(client: client).closeWindow(makeWindow(bundle: nil))
    XCTAssertEqual(client.closedTokens.count, 1)
  }

  func testCloseRequiresPermissionAndPropagatesUnsupportedButton() async {
    let untrusted = ClosingClient()
    untrusted.trusted = false
    await assertFailure(.permissionRequired) {
      try await AXWindowCloser(client: untrusted).closeWindow(makeWindow())
    }
    XCTAssertTrue(untrusted.closedTokens.isEmpty)
    let unsupported = ClosingClient()
    unsupported.closeError = .closeUnavailable
    await assertFailure(.closeUnavailable) {
      try await AXWindowCloser(client: unsupported).closeWindow(makeWindow())
    }
  }

  func testQuitDeduplicatesProcessesAndDoesNotCloseIndividualWindows() async throws {
    let client = ClosingClient()
    try await AXWindowCloser(client: client).quitApplication(windows: [makeWindow(), makeWindow()])
    XCTAssertEqual(client.terminated, [42])
    XCTAssertTrue(client.closedTokens.isEmpty)
    XCTAssertFalse(client.performedOnMainThread)
  }

  func testQuitResolvesMultipleProcessesInOneApplicationGroup() async throws {
    let client = ClosingClient()
    client.referenceOwner = nil
    try await AXWindowCloser(client: client).quitApplication(
      windows: [makeWindow(), makeWindow(pid: 43)])
    XCTAssertEqual(client.terminated, [42, 43])
  }

  func testQuitValidatesAllProcessesBeforeAnyTermination() async {
    let client = ClosingClient()
    await assertFailure(.unavailableWindow) {
      try await AXWindowCloser(client: client).quitApplication(
        windows: [makeWindow(), makeWindow(pid: 43, reference: false)])
    }
    XCTAssertTrue(client.terminated.isEmpty)
  }

  func testQuitRequiresReferenceForEachPIDButAllowsInventorySibling() async throws {
    let client = ClosingClient()
    try await AXWindowCloser(client: client).quitApplication(
      windows: [makeWindow(reference: false), makeWindow()])
    XCTAssertEqual(client.terminated, [42])
  }

  func testQuitDetectsLaunchChangeDuringPreparation() async {
    let client = ClosingClient()
    client.changeLaunchAfterFirstLookup = true
    await assertFailure(.applicationChanged) {
      try await AXWindowCloser(client: client).quitApplication(windows: [makeWindow()])
    }
    XCTAssertTrue(client.terminated.isEmpty)
  }

  func testQuitReportsRejectedNormalRequest() async {
    let client = ClosingClient()
    client.acceptsTermination = false
    await assertFailure(.quitRejected) {
      try await AXWindowCloser(client: client).quitApplication(windows: [makeWindow()])
    }
    XCTAssertEqual(client.terminated, [42])
  }

  private func assertFailure(
    _ expected: AXWindowClosingError, operation: () async throws -> Void,
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    do {
      try await operation()
      XCTFail("Expected failure", file: file, line: line)
    } catch {
      XCTAssertEqual(error as? AXWindowClosingError, expected, file: file, line: line)
    }
  }

  private func makeWindow(
    pid: pid_t = 42, bundle: String? = "test.app", reference: Bool = true
  ) -> WindowItem {
    WindowItem(
      processIdentifier: pid, applicationBundleIdentifier: bundle,
      applicationName: "Test", title: "Same title",
      accessibilityReference: reference
        ? AXWindowReference(element: AXUIElementCreateApplication(pid)) : nil)
  }
}

private final class ClosingClient: AXWindowClosingClient, @unchecked Sendable {
  var trusted = true
  var referenceOwner: pid_t? = 42
  var bundleIdentifier: String? = "test.app"
  var closeError: AXWindowClosingError?
  var acceptsTermination = true
  var changeLaunchAfterFirstLookup = false
  private var lookups = 0
  private(set) var closedTokens: [UInt64] = []
  private(set) var terminated: [pid_t] = []
  private(set) var performedOnMainThread = false

  var isProcessTrusted: Bool { trusted }

  func application(for processIdentifier: pid_t) -> WindowClosingApplication? {
    lookups += 1
    return WindowClosingApplication(
      processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier,
      launchDate: Date(
        timeIntervalSince1970:
          changeLaunchAfterFirstLookup && lookups > 1 ? 200 : 100))
  }

  func owner(of reference: AXWindowReference) throws -> pid_t {
    if let referenceOwner { return referenceOwner }
    var processIdentifier: pid_t = 0
    let error = AXUIElementGetPid(reference.element, &processIdentifier)
    guard error == .success else { throw AXWindowClosingError.unavailableWindow }
    return processIdentifier
  }

  func pressCloseButton(of reference: AXWindowReference) throws {
    performedOnMainThread = Thread.isMainThread
    if let closeError { throw closeError }
    closedTokens.append(reference.identityToken)
  }

  func terminate(_ application: WindowClosingApplication) -> Bool {
    performedOnMainThread = Thread.isMainThread
    terminated.append(application.processIdentifier)
    return acceptsTermination
  }
}
