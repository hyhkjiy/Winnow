import XCTest

@testable import Winnow

final class SettingsStoreTests: XCTestCase {
  func testConfirmationIsEnabledWithoutSavedPreference() throws {
    try withDefaults { defaults in
      XCTAssertTrue(SettingsStore(defaults: defaults).requiresCloseConfirmation)
    }
  }

  func testDisabledConfirmationPersistsAcrossInstances() throws {
    try withDefaults { defaults in
      let settings = SettingsStore(defaults: defaults)
      settings.requiresCloseConfirmation = false

      XCTAssertFalse(SettingsStore(defaults: defaults).requiresCloseConfirmation)
    }
  }

  func testSiteCatalogAndChromeDirectoryPersist() throws {
    try withDefaults { defaults in
      let settings = SettingsStore(defaults: defaults)
      let catalogURL = URL(fileURLWithPath: "/tmp/custom-sites.json")
      let chromeURL = URL(fileURLWithPath: "/tmp/Chrome", isDirectory: true)
      settings.siteCatalogURL = catalogURL
      settings.chromeBookmarkDirectoryURL = chromeURL

      let restored = SettingsStore(defaults: defaults)
      XCTAssertEqual(restored.siteCatalogURL, catalogURL)
      XCTAssertEqual(restored.chromeBookmarkDirectoryURL, chromeURL)

      restored.chromeBookmarkDirectoryURL = nil
      XCTAssertNil(SettingsStore(defaults: defaults).chromeBookmarkDirectoryURL)
    }
  }

  func testSearchHintPresentationStopsAtLimit() throws {
    try withDefaults { defaults in
      let settings = SettingsStore(defaults: defaults, searchHintPresentationLimit: 2)

      XCTAssertTrue(settings.recordSearchHintPresentation())
      XCTAssertTrue(settings.recordSearchHintPresentation())
      XCTAssertFalse(settings.recordSearchHintPresentation())
      XCTAssertEqual(settings.searchHintPresentationCount, 2)
      XCTAssertEqual(SettingsStore(defaults: defaults).searchHintPresentationCount, 2)
    }
  }

  func testExistingUserDefaultsKeysRemainCompatible() throws {
    try withDefaults { defaults in
      defaults.set(false, forKey: "requiresCloseConfirmation")
      defaults.set("/tmp/legacy-sites.json", forKey: "siteCatalogPath")
      defaults.set("/tmp/Chrome", forKey: "chromeBookmarkDirectoryPath")
      defaults.set(2, forKey: "searchHintPresentationCount")

      let settings = SettingsStore(defaults: defaults)

      XCTAssertFalse(settings.requiresCloseConfirmation)
      XCTAssertEqual(settings.siteCatalogURL.path, "/tmp/legacy-sites.json")
      XCTAssertEqual(settings.chromeBookmarkDirectoryURL?.path, "/tmp/Chrome")
      XCTAssertEqual(settings.searchHintPresentationCount, 2)
    }
  }

  private func withDefaults(_ body: (UserDefaults) -> Void) throws {
    let suiteName = "WinnowTests.SettingsStore.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    body(defaults)
  }
}
