import XCTest

@testable import Winnow

@MainActor
final class CloseCommandControllerTests: XCTestCase {
  private func withPreferences(
    _ body: (CloseConfirmationPreferences) async throws -> Void
  ) async rethrows {
    let name = "CloseCommandTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    try await body(CloseConfirmationPreferences(defaults: defaults))
  }

  private let target = CloseCommandTarget.window(
    WindowItem(processIdentifier: 42, applicationName: "Editor", title: "Document"))

  func testTabSelectionNeverDispatchesWindowClose() async {
    let tab = BrowserTab(
      browserBundleIdentifier: "com.google.Chrome", browserName: "Chrome",
      windowIdentifier: 7, windowTitle: "Work", title: "Documentation",
      url: "https://example.com", index: 1, nativeIdentifier: "99")
    let parent = WindowItem(processIdentifier: 42, applicationName: "Chrome", title: "Work")
    let node = WindowSearchNode(
      id: .tab(tab.id), kind: .tab, displayTitle: tab.title, window: parent, tab: tab)
    XCTAssertEqual(CloseCommandTarget(node: node), .tab(tab))
    XCTAssertEqual(CloseCommandTarget.tab(tab).actionTitle, "Close Tab")
    await withPreferences { preferences in
      preferences.requiresConfirmation = false
      var performed: CloseCommandTarget?
      let controller = CloseCommandController(
        preferences: preferences,
        confirm: { _ in .init(confirmed: true, suppressFutureConfirmation: false) },
        perform: { performed = $0 }, reportError: { _ in XCTFail() })
      await controller.close(.tab(tab)) {}
      XCTAssertEqual(performed, .tab(tab))
    }
  }

  func testCancelDoesNotCloseHideOrPersistSuppression() async {
    await withPreferences { preferences in
      var performed = false
      var hidden = false
      let controller = CloseCommandController(
        preferences: preferences,
        confirm: { _ in .init(confirmed: false, suppressFutureConfirmation: true) },
        perform: { _ in performed = true },
        reportError: { _ in XCTFail("No operation should run") })
      await controller.close(target) { hidden = true }
      XCTAssertFalse(performed)
      XCTAssertFalse(hidden)
      XCTAssertTrue(preferences.requiresConfirmation)
      XCTAssertFalse(controller.isHandlingClose)
    }
  }

  func testConfirmedSuppressionSkipsSubsequentConfirmationAndCanBeReenabled() async {
    await withPreferences { preferences in
      var prompts = 0
      var performed: [CloseCommandTarget] = []
      let controller = CloseCommandController(
        preferences: preferences,
        confirm: { _ in
          prompts += 1
          return .init(confirmed: true, suppressFutureConfirmation: true)
        },
        perform: { performed.append($0) }, reportError: { _ in XCTFail() })
      await controller.close(target) {}
      await controller.close(target) {}
      XCTAssertEqual(prompts, 1)
      XCTAssertEqual(performed, [target, target])
      preferences.requiresConfirmation = true
      await controller.close(target) {}
      XCTAssertEqual(prompts, 2)
    }
  }

  func testConfirmationUsesCapturedTargetEvenWhenSelectionChanges() async throws {
    try await withPreferences { preferences in
      let session = SearchSession()
      session.replaceWindows(with: [
        WindowItem(processIdentifier: 42, applicationName: "Editor", title: "First"),
        WindowItem(processIdentifier: 42, applicationName: "Editor", title: "Second"),
      ])
      let group = try XCTUnwrap(session.entries.first)
      session.selectNode(id: group.children[0].id)
      let original = try XCTUnwrap(CloseCommandTarget(node: session.selectedNode!))
      var performed: CloseCommandTarget?
      let controller = CloseCommandController(
        preferences: preferences,
        confirm: { presented in
          XCTAssertEqual(presented, original)
          session.selectNode(id: group.id)
          return .init(confirmed: true, suppressFutureConfirmation: false)
        },
        perform: { performed = $0 }, reportError: { _ in XCTFail() })
      await controller.close(original) {}
      XCTAssertEqual(performed, original)
      XCTAssertTrue(preferences.requiresConfirmation)
      XCTAssertEqual(
        CloseCommandTarget(node: group),
        .application(name: "Editor", windows: group.children.compactMap(\.window)))
    }
  }

  func testConcurrentCloseIsIgnoredAndFailureResetsBusyState() async {
    await withPreferences { preferences in
      preferences.requiresConfirmation = false
      let started = expectation(description: "close started")
      var continuation: CheckedContinuation<Void, Error>?
      var calls = 0
      var errors = 0
      let controller = CloseCommandController(
        preferences: preferences,
        confirm: { _ in
          XCTFail("Confirmation disabled")
          return .init(confirmed: false, suppressFutureConfirmation: false)
        },
        perform: { _ in
          calls += 1
          try await withCheckedThrowingContinuation {
            continuation = $0
            started.fulfill()
          }
        }, reportError: { _ in errors += 1 })
      let first = Task { await controller.close(target) {} }
      await fulfillment(of: [started], timeout: 1)
      XCTAssertTrue(controller.isHandlingClose)
      await controller.close(target) { XCTFail("Must ignore concurrent command") }
      XCTAssertEqual(calls, 1)
      continuation?.resume(throwing: NSError(domain: "test", code: 1))
      await first.value
      XCTAssertEqual(errors, 1)
      XCTAssertFalse(controller.isHandlingClose)
    }
  }
}
