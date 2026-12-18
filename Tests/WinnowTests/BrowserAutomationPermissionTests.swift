import ApplicationServices
import Foundation
import XCTest

@testable import Winnow

final class BrowserAutomationPermissionTests: XCTestCase {
  func testStatusesMapsRunningAndStoppedBrowsersWithoutProbingStoppedOnes() async {
    let probed = LockedBox<[(String, Bool)]>([])
    let browsers = [
      BrowserTabScripts.Browser(bundleIdentifier: "com.google.Chrome", name: "Google Chrome", dialect: .chromium),
      BrowserTabScripts.Browser(bundleIdentifier: "com.citrolabs.ego.lite", name: "ego lite", dialect: .chromium),
      BrowserTabScripts.Browser(bundleIdentifier: "com.apple.Safari", name: "Safari", dialect: .safari),
      BrowserTabScripts.Browser(bundleIdentifier: "com.example.Granted", name: "Granted", dialect: .chromium),
      BrowserTabScripts.Browser(bundleIdentifier: "com.example.Missing", name: "Missing", dialect: .safari),
      BrowserTabScripts.Browser(bundleIdentifier: "com.example.Weird", name: "Weird", dialect: .safari),
    ]
    let client = BrowserAutomationPermissionClient(
      browsers: browsers,
      runningBundleIdentifiers: {
        [
          "com.google.Chrome",
          "com.citrolabs.ego.lite",
          "com.example.Granted",
          "com.example.Weird",
        ]
      },
      isInstalled: { bundleID in
        bundleID != "com.example.Missing"
      },
      determinePermission: { bundleID, askUser in
        probed.withLock { $0.append((bundleID, askUser)) }
        switch bundleID {
        case "com.google.Chrome":
          return OSStatus(errAEEventWouldRequireUserConsent)
        case "com.citrolabs.ego.lite":
          return OSStatus(errAEEventNotPermitted)
        case "com.example.Granted":
          return noErr
        case "com.example.Weird":
          return OSStatus(-9999)
        default:
          return OSStatus(procNotFound)
        }
      }
    )

    let statuses = await client.statuses()

    XCTAssertEqual(
      statuses,
      [
        BrowserAutomationPermissionEntry(
          bundleIdentifier: "com.google.Chrome",
          name: "Google Chrome",
          status: .notDetermined
        ),
        BrowserAutomationPermissionEntry(
          bundleIdentifier: "com.citrolabs.ego.lite",
          name: "ego lite",
          status: .denied
        ),
        BrowserAutomationPermissionEntry(
          bundleIdentifier: "com.apple.Safari",
          name: "Safari",
          status: .notRunning
        ),
        BrowserAutomationPermissionEntry(
          bundleIdentifier: "com.example.Granted",
          name: "Granted",
          status: .granted
        ),
        BrowserAutomationPermissionEntry(
          bundleIdentifier: "com.example.Missing",
          name: "Missing",
          status: .notInstalled
        ),
        BrowserAutomationPermissionEntry(
          bundleIdentifier: "com.example.Weird",
          name: "Weird",
          status: .unavailable
        ),
      ]
    )

    let recordedProbes = probed.withLock { $0 }
    XCTAssertEqual(
      recordedProbes.map(\.0),
      ["com.google.Chrome", "com.citrolabs.ego.lite", "com.example.Granted", "com.example.Weird"]
    )
    XCTAssertTrue(recordedProbes.allSatisfy { !$0.1 })
  }

  func testRequestAccessRunsOffMainThreadForRunningBrowserAndSkipsStoppedBrowser() async {
    let calls = LockedBox<[(String, Bool, Bool)]>([])
    let client = BrowserAutomationPermissionClient(
      browsers: BrowserTabScripts.supportedBrowsers,
      runningBundleIdentifiers: { ["com.google.Chrome"] },
      isInstalled: { $0 != "com.citrolabs.ego.lite" },
      determinePermission: { bundleID, askUser in
        calls.withLock { $0.append((bundleID, askUser, Thread.isMainThread)) }
        return noErr
      }
    )

    let chromeResult = await client.requestAccess(for: "com.google.Chrome")
    let safariResult = await client.requestAccess(for: "com.apple.Safari")
    let missingResult = await client.requestAccess(for: "com.citrolabs.ego.lite")

    XCTAssertEqual(chromeResult, .granted)
    XCTAssertEqual(safariResult, .notRunning)
    XCTAssertEqual(missingResult, .notInstalled)

    let recorded = calls.withLock { $0 }
    XCTAssertEqual(recorded.count, 1)
    XCTAssertEqual(recorded[0].0, "com.google.Chrome")
    XCTAssertTrue(recorded[0].1)
    XCTAssertFalse(recorded[0].2)
  }

  func testOpenSystemSettingsOpensAutomationURL() {
    let openedURL = LockedBox<URL?>(nil)
    let client = BrowserAutomationPermissionClient(
      openURL: { url in
        openedURL.withLock { $0 = url }
      }
    )

    client.openSystemSettings()

    XCTAssertEqual(
      openedURL.withLock { $0 },
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    )
  }

  @MainActor
  func testPermissionStatusMonitorTracksRequestingStateAndPreventsStaleRefreshOverwrite() async {
    let client = ControlledBrowserAutomationClient()
    let monitor = PermissionStatusMonitor(
      accessibilityClient: AccessibilityPermissionClient(),
      screenCaptureClient: ScreenCapturePermissionClient(),
      browserAutomationClient: client
    )

    let refreshTask = Task { @MainActor in
      await monitor.refreshBrowserAutomationNow()
    }
    await client.waitForStatusCall()

    let requestTask = Task { @MainActor in
      await monitor.requestBrowserAutomationNow(for: "com.google.Chrome")
    }
    await client.waitForRequestCall()

    XCTAssertEqual(monitor.requestingBrowserBundleIdentifiers, ["com.google.Chrome"])

    await client.resumeRequest(with: .granted)
    await requestTask.value

    XCTAssertTrue(monitor.requestingBrowserBundleIdentifiers.isEmpty)
    XCTAssertEqual(
      monitor.browserAutomationStatuses.first(where: { $0.bundleIdentifier == "com.google.Chrome" })?.status,
      .granted
    )

    await client.resumeStatus(with: [
      BrowserAutomationPermissionEntry(
        bundleIdentifier: "com.google.Chrome",
        name: "Google Chrome",
        status: .notDetermined
      ),
      BrowserAutomationPermissionEntry(
        bundleIdentifier: "com.citrolabs.ego.lite",
        name: "ego lite",
        status: .notRunning
      ),
      BrowserAutomationPermissionEntry(
        bundleIdentifier: "com.apple.Safari",
        name: "Safari",
        status: .denied
      ),
    ])
    await refreshTask.value

    XCTAssertEqual(
      monitor.browserAutomationStatuses.first(where: { $0.bundleIdentifier == "com.google.Chrome" })?.status,
      .granted
    )

    monitor.openBrowserAutomationSettings()
    XCTAssertEqual(client.openSettingsCallCount(), 1)
  }

  @MainActor
  func testSettingsViewModelForwardsBrowserAutomationActions() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)
    let client = StubBrowserAutomationClient(
      entries: [
        BrowserAutomationPermissionEntry(
          bundleIdentifier: "com.google.Chrome",
          name: "Google Chrome",
          status: .notDetermined
        ),
        BrowserAutomationPermissionEntry(
          bundleIdentifier: "com.citrolabs.ego.lite",
          name: "ego lite",
          status: .notRunning
        ),
        BrowserAutomationPermissionEntry(
          bundleIdentifier: "com.apple.Safari",
          name: "Safari",
          status: .granted
        ),
      ],
      requestStatus: .granted
    )
    let permissions = PermissionStatusMonitor(
      accessibilityClient: AccessibilityPermissionClient(),
      screenCaptureClient: ScreenCapturePermissionClient(),
      browserAutomationClient: client
    )
    let model = SettingsViewModel(
      settings: settings,
      siteLibrary: library,
      permissions: permissions
    )

    model.refresh()
    for _ in 0..<50 {
      if permissions.browserAutomationStatuses.first(where: { $0.bundleIdentifier == "com.apple.Safari" })?.status == .granted {
        break
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(
      permissions.browserAutomationStatuses.first(where: { $0.bundleIdentifier == "com.apple.Safari" })?.status,
      .granted
    )

    model.requestBrowserAutomation(for: "com.google.Chrome")
    for _ in 0..<50 {
      if permissions.browserAutomationStatuses.first(where: { $0.bundleIdentifier == "com.google.Chrome" })?.status == .granted {
        break
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(
      permissions.browserAutomationStatuses.first(where: { $0.bundleIdentifier == "com.google.Chrome" })?.status,
      .granted
    )

    model.openBrowserAutomationSettings()
    XCTAssertEqual(client.openSettingsCallCount(), 1)
  }
}

private final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) {
    self.value = value
  }

  func withLock<T>(_ body: (inout Value) -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body(&value)
  }
}

private actor ControlledBrowserAutomationClient: BrowserAutomationPermissionChecking {
  private var statusContinuation: CheckedContinuation<[BrowserAutomationPermissionEntry], Never>?
  private var statusCalled = false
  private var statusCalledWaiter: CheckedContinuation<Void, Never>?

  private var requestContinuation: CheckedContinuation<BrowserAutomationAuthorizationStatus, Never>?
  private var requestCalled = false
  private var requestCalledWaiter: CheckedContinuation<Void, Never>?

  private let openCount = LockedBox(0)

  func statuses() async -> [BrowserAutomationPermissionEntry] {
    statusCalled = true
    statusCalledWaiter?.resume()
    statusCalledWaiter = nil
    return await withCheckedContinuation { continuation in
      statusContinuation = continuation
    }
  }

  func requestAccess(for bundleIdentifier: String) async -> BrowserAutomationAuthorizationStatus {
    requestCalled = true
    requestCalledWaiter?.resume()
    requestCalledWaiter = nil
    return await withCheckedContinuation { continuation in
      requestContinuation = continuation
    }
  }

  nonisolated func openSystemSettings() {
    openCount.withLock { $0 += 1 }
  }

  nonisolated func openSettingsCallCount() -> Int {
    openCount.withLock { $0 }
  }

  func waitForStatusCall() async {
    if statusCalled { return }
    await withCheckedContinuation { continuation in
      statusCalledWaiter = continuation
    }
  }

  func waitForRequestCall() async {
    if requestCalled { return }
    await withCheckedContinuation { continuation in
      requestCalledWaiter = continuation
    }
  }

  func resumeStatus(with entries: [BrowserAutomationPermissionEntry]) {
    statusContinuation?.resume(returning: entries)
    statusContinuation = nil
  }

  func resumeRequest(with status: BrowserAutomationAuthorizationStatus) {
    requestContinuation?.resume(returning: status)
    requestContinuation = nil
  }
}

private actor StubBrowserAutomationClient: BrowserAutomationPermissionChecking {
  let entries: [BrowserAutomationPermissionEntry]
  let requestStatus: BrowserAutomationAuthorizationStatus
  private let openCount = LockedBox(0)

  init(
    entries: [BrowserAutomationPermissionEntry],
    requestStatus: BrowserAutomationAuthorizationStatus
  ) {
    self.entries = entries
    self.requestStatus = requestStatus
  }

  func statuses() async -> [BrowserAutomationPermissionEntry] {
    entries
  }

  func requestAccess(for bundleIdentifier: String) async -> BrowserAutomationAuthorizationStatus {
    requestStatus
  }

  nonisolated func openSystemSettings() {
    openCount.withLock { $0 += 1 }
  }

  nonisolated func openSettingsCallCount() -> Int {
    openCount.withLock { $0 }
  }
}
