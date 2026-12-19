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

  func testRefreshIfStaleCoalescesAndRefreshDynamicStateIfVisibleSkipsHiddenWindow() throws {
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

    var availabilityCalls = 0
    let model = SettingsViewModel(
      settings: settings,
      siteLibrary: library,
      permissions: permissions,
      replyClassifierAvailabilityProvider: {
        availabilityCalls += 1
        return .unsupportedOS
      }
    )

    model.refreshIfStale(minimumInterval: 60)
    XCTAssertEqual(availabilityCalls, 1)
    model.refreshIfStale(minimumInterval: 60)
    XCTAssertEqual(availabilityCalls, 1)
    model.refresh()
    XCTAssertEqual(availabilityCalls, 2)

    let controller = SettingsWindowController(
      permissionStatus: permissions,
      settings: settings,
      siteLibrary: library
    )
    XCTAssertEqual(controller.window?.isVisible, false)
    // 隐藏状态下调用不应崩溃或强制显示窗口。
    controller.refreshDynamicStateIfVisible()
    XCTAssertEqual(controller.window?.isVisible, false)
  }
}
