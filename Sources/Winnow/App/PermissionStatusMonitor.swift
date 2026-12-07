import Observation

@Observable
final class PermissionStatusMonitor {
  private let accessibilityClient: AccessibilityPermissionClient
  private let screenCaptureClient: ScreenCapturePermissionClient

  private(set) var isAccessibilityGranted = false
  private(set) var isScreenCaptureGranted = false

  init(
    accessibilityClient: AccessibilityPermissionClient,
    screenCaptureClient: ScreenCapturePermissionClient
  ) {
    self.accessibilityClient = accessibilityClient
    self.screenCaptureClient = screenCaptureClient
    refresh()
  }

  func refresh() {
    isAccessibilityGranted = accessibilityClient.isTrusted
    isScreenCaptureGranted = screenCaptureClient.isGranted
  }

  func requestAccessibility() {
    accessibilityClient.requestAccess()
    refresh()
  }

  func requestScreenCapture() {
    screenCaptureClient.requestAccess()
    refresh()
  }
}
