import AppKit
import XCTest

@testable import Winnow

final class ApplicationMenuTests: XCTestCase {
  func testEditMenuProvidesStandardTextEditingShortcuts() throws {
    let menu = WinnowApp.makeMainMenu(application: NSApplication.shared)
    let editMenu = try XCTUnwrap(menu.items.compactMap(\.submenu).first { $0.title == "Edit" })
    let items = editMenu.items.filter { !$0.isSeparatorItem }

    XCTAssertTrue(
      items.contains { $0.keyEquivalent == "x" && $0.action == #selector(NSText.cut(_:)) })
    XCTAssertTrue(
      items.contains { $0.keyEquivalent == "c" && $0.action == #selector(NSText.copy(_:)) })
    XCTAssertTrue(
      items.contains { $0.keyEquivalent == "v" && $0.action == #selector(NSText.paste(_:)) })
    XCTAssertTrue(
      items.contains {
        $0.keyEquivalent == "a" && $0.action == #selector(NSText.selectAll(_:))
      })
    XCTAssertTrue(
      items.contains { $0.keyEquivalent == "z" && $0.action == Selector(("undo:")) })
    XCTAssertTrue(
      items.contains {
        $0.keyEquivalent == "z" && $0.action == Selector(("redo:"))
          && $0.keyEquivalentModifierMask.contains(.shift)
      })
  }

  func testApplicationMenuProvidesSettingsShortcut() throws {
    let menu = WinnowApp.makeMainMenu(application: NSApplication.shared)
    let applicationMenu = try XCTUnwrap(menu.items.first?.submenu)
    let settingsItem = try XCTUnwrap(
      applicationMenu.items.first {
        $0.action == #selector(AppDelegate.showSettings(_:))
      })

    XCTAssertEqual(settingsItem.keyEquivalent, ",")
  }
}
