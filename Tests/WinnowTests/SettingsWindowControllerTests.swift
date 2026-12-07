import SwiftUI
import XCTest

@testable import Winnow

@MainActor
final class SettingsWindowControllerTests: XCTestCase {
  func testWindowHostsSwiftUISettingsView() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)
    let permissions = PermissionStatusMonitor(
      accessibilityClient: AccessibilityPermissionClient(),
      screenCaptureClient: ScreenCapturePermissionClient()
    )

    let controller = SettingsWindowController(
      permissionStatus: permissions,
      settings: settings,
      siteLibrary: library
    )

    XCTAssertEqual(controller.window?.title, "Winnow 设置")
    XCTAssertTrue(controller.window?.contentViewController is NSHostingController<SettingsView>)
  }
}
