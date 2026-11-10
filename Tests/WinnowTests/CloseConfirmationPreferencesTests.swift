import XCTest

@testable import Winnow

final class CloseConfirmationPreferencesTests: XCTestCase {
  func testConfirmationIsEnabledWithoutSavedPreference() throws {
    try withDefaults { defaults in
      XCTAssertTrue(CloseConfirmationPreferences(defaults: defaults).requiresConfirmation)
    }
  }

  func testDisabledConfirmationPersistsAcrossInstances() throws {
    try withDefaults { defaults in
      let preferences = CloseConfirmationPreferences(defaults: defaults)
      preferences.requiresConfirmation = false

      XCTAssertFalse(CloseConfirmationPreferences(defaults: defaults).requiresConfirmation)
    }
  }

  func testConfirmationCanBeEnabledAgain() throws {
    try withDefaults { defaults in
      let preferences = CloseConfirmationPreferences(defaults: defaults)
      preferences.requiresConfirmation = false
      let otherPreferences = CloseConfirmationPreferences(defaults: defaults)
      otherPreferences.requiresConfirmation = true

      XCTAssertTrue(preferences.requiresConfirmation)
      XCTAssertTrue(CloseConfirmationPreferences(defaults: defaults).requiresConfirmation)
    }
  }

  private func withDefaults(_ body: (UserDefaults) -> Void) throws {
    let suiteName = "WinnowTests.CloseConfirmationPreferences.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    body(defaults)
  }
}
