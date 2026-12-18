import Observation

@MainActor
@Observable
final class PermissionStatusMonitor {
  private let accessibilityClient: AccessibilityPermissionClient
  private let screenCaptureClient: ScreenCapturePermissionClient
  private let browserAutomationClient: any BrowserAutomationPermissionChecking

  private(set) var isAccessibilityGranted = false
  private(set) var isScreenCaptureGranted = false
  private(set) var browserAutomationStatuses: [BrowserAutomationPermissionEntry] =
    BrowserTabScripts.supportedBrowsers.map {
      BrowserAutomationPermissionEntry(
        bundleIdentifier: $0.bundleIdentifier,
        name: $0.name,
        status: .notRunning
      )
    }
  private(set) var requestingBrowserBundleIdentifiers: Set<String> = []

  private var browserRefreshTask: Task<Void, Never>?
  private var browserRefreshGeneration = 0

  init(
    accessibilityClient: AccessibilityPermissionClient,
    screenCaptureClient: ScreenCapturePermissionClient,
    browserAutomationClient: any BrowserAutomationPermissionChecking = BrowserAutomationPermissionClient()
  ) {
    self.accessibilityClient = accessibilityClient
    self.screenCaptureClient = screenCaptureClient
    self.browserAutomationClient = browserAutomationClient
    refresh()
  }

  func refresh() {
    isAccessibilityGranted = accessibilityClient.isTrusted
    isScreenCaptureGranted = screenCaptureClient.isGranted
  }

  func refreshBrowserAutomation() {
    browserRefreshTask?.cancel()
    browserRefreshTask = Task { @MainActor [weak self] in
      await self?.refreshBrowserAutomationNow()
    }
  }

  func refreshBrowserAutomationNow() async {
    browserRefreshGeneration += 1
    let generation = browserRefreshGeneration
    let statuses = await browserAutomationClient.statuses()
    guard !Task.isCancelled, generation == browserRefreshGeneration else {
      return
    }
    browserAutomationStatuses = statuses
  }

  func requestAccessibility() {
    accessibilityClient.requestAccess()
    refresh()
  }

  func requestScreenCapture() {
    screenCaptureClient.requestAccess()
    refresh()
  }

  func requestBrowserAutomation(for bundleIdentifier: String) {
    guard !requestingBrowserBundleIdentifiers.contains(bundleIdentifier) else {
      return
    }
    Task { @MainActor [weak self] in
      await self?.requestBrowserAutomationNow(for: bundleIdentifier)
    }
  }

  func requestBrowserAutomationNow(for bundleIdentifier: String) async {
    guard !requestingBrowserBundleIdentifiers.contains(bundleIdentifier) else {
      return
    }
    requestingBrowserBundleIdentifiers.insert(bundleIdentifier)
    defer { requestingBrowserBundleIdentifiers.remove(bundleIdentifier) }

    let status = await browserAutomationClient.requestAccess(for: bundleIdentifier)
    browserRefreshGeneration += 1
    if let index = browserAutomationStatuses.firstIndex(where: {
      $0.bundleIdentifier == bundleIdentifier
    }) {
      let existing = browserAutomationStatuses[index]
      browserAutomationStatuses[index] = BrowserAutomationPermissionEntry(
        bundleIdentifier: existing.bundleIdentifier,
        name: existing.name,
        status: status
      )
    }
  }

  func openBrowserAutomationSettings() {
    browserAutomationClient.openSystemSettings()
  }
}
