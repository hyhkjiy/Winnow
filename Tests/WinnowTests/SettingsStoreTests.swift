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

  func testWorkSourceBadgeDefaultsCustomizationAndNotification() throws {
    try withDefaults { defaults in
      let defaultHexes = WorkSource.allCases.map(WorkSourceBadgePalette.defaultHex)
      XCTAssertEqual(Set(defaultHexes).count, WorkSource.allCases.count)

      let settings = SettingsStore(defaults: defaults)
      XCTAssertFalse(settings.isSourceBadgeColorCustomized(for: .claudeCode))
      XCTAssertEqual(
        settings.sourceBadgeHex(for: .claudeCode),
        WorkSourceBadgePalette.defaultHex(for: .claudeCode))

      var notificationCount = 0
      let token = NotificationCenter.default.addObserver(
        forName: SettingsStore.workSourceColorsDidChangeNotification,
        object: settings,
        queue: nil
      ) { _ in
        notificationCount += 1
      }
      defer { NotificationCenter.default.removeObserver(token) }

      settings.setSourceBadgeHex("#ff5500", for: .claudeCode)
      XCTAssertTrue(settings.isSourceBadgeColorCustomized(for: .claudeCode))
      XCTAssertEqual(settings.sourceBadgeHex(for: .claudeCode), "#FF5500")
      XCTAssertEqual(notificationCount, 1)

      // Persists across instances
      let restored = SettingsStore(defaults: defaults)
      XCTAssertEqual(restored.sourceBadgeHex(for: .claudeCode), "#FF5500")
      XCTAssertTrue(restored.isSourceBadgeColorCustomized(for: .claudeCode))

      // Invalid hex is ignored
      settings.setSourceBadgeHex("not-a-hex", for: .claudeCode)
      XCTAssertEqual(settings.sourceBadgeHex(for: .claudeCode), "#FF5500")
      XCTAssertEqual(notificationCount, 1)

      // Setting back to default clears override
      settings.setSourceBadgeHex(WorkSourceBadgePalette.defaultHex(for: .claudeCode), for: .claudeCode)
      XCTAssertFalse(settings.isSourceBadgeColorCustomized(for: .claudeCode))
      XCTAssertEqual(notificationCount, 2)

      // Reset all clears remaining overrides
      settings.setSourceBadgeHex("123456", for: .codex)
      settings.setSourceBadgeHex("#abcdef", for: .geminiCLI)
      XCTAssertEqual(settings.workSourceColorOverrides.count, 2)
      settings.resetAllSourceBadgeColors()
      XCTAssertTrue(settings.workSourceColorOverrides.isEmpty)
      XCTAssertFalse(settings.isSourceBadgeColorCustomized(for: .codex))
      XCTAssertFalse(settings.isSourceBadgeColorCustomized(for: .geminiCLI))
    }
  }

  func testWorkSourceBadgePaletteNormalizationAndAdaptiveColors() {
    XCTAssertEqual(WorkSourceBadgePalette.normalizedHex(" #a1b2c3 "), "#A1B2C3")
    XCTAssertEqual(WorkSourceBadgePalette.normalizedHex("10a37f"), "#10A37F")
    XCTAssertNil(WorkSourceBadgePalette.normalizedHex("#12345"))
    XCTAssertNil(WorkSourceBadgePalette.normalizedHex("#GGGGGG"))

    let fill = WorkSourceBadgePalette.nsFillColor(hex: "#10A37F")
    let border = WorkSourceBadgePalette.nsBorderColor(hex: "#10A37F")
    let text = WorkSourceBadgePalette.nsTextColor(hex: "#10A37F")
    XCTAssertNotNil(fill.usingColorSpace(.sRGB))
    XCTAssertNotNil(border.usingColorSpace(.sRGB))
    XCTAssertNotNil(text.usingColorSpace(.sRGB))
  }

  func testReplyClassificationPersistsAndNotifiesOnlyOnChange() throws {
    try withDefaults { defaults in
      let settings = SettingsStore(defaults: defaults)
      XCTAssertFalse(settings.isReplyClassificationEnabled)

      var notificationCount = 0
      let token = NotificationCenter.default.addObserver(
        forName: SettingsStore.replyClassificationDidChangeNotification,
        object: settings,
        queue: nil
      ) { _ in
        notificationCount += 1
      }
      defer { NotificationCenter.default.removeObserver(token) }

      settings.isReplyClassificationEnabled = false
      XCTAssertEqual(notificationCount, 0)

      settings.isReplyClassificationEnabled = true
      XCTAssertTrue(defaults.bool(forKey: SettingsStore.useReplyClassificationKey))
      XCTAssertEqual(notificationCount, 1)

      settings.isReplyClassificationEnabled = true
      XCTAssertEqual(notificationCount, 1)

      let restored = SettingsStore(defaults: defaults)
      XCTAssertTrue(restored.isReplyClassificationEnabled)
    }
  }

  func testReplyClassifierBackendOptionsPersistAndNotify() throws {
    try withDefaults { defaults in
      let settings = SettingsStore(defaults: defaults)
      XCTAssertEqual(settings.replyClassifierBackend, .foundationModels)
      XCTAssertEqual(settings.replyClassifierOpenAIBaseURL, SettingsStore.defaultOpenAIBaseURL)
      XCTAssertEqual(settings.replyClassifierOpenAIModel, "")
      XCTAssertEqual(settings.replyClassifierDownloadSource, .modelScope)
      XCTAssertEqual(settings.replyClassifierLocalModelPath, "")

      var notificationCount = 0
      let token = NotificationCenter.default.addObserver(
        forName: SettingsStore.replyClassificationDidChangeNotification,
        object: settings,
        queue: nil
      ) { _ in
        notificationCount += 1
      }
      defer { NotificationCenter.default.removeObserver(token) }

      settings.replyClassifierBackend = .openAICompatible
      settings.replyClassifierOpenAIBaseURL = "https://api.example.com/v1"
      settings.replyClassifierOpenAIModel = "qwen2.5:0.5b"
      settings.replyClassifierDownloadSource = .hfMirror
      settings.replyClassifierLocalModelPath = "/tmp/model.gguf"
      XCTAssertEqual(notificationCount, 5)

      let restored = SettingsStore(defaults: defaults)
      XCTAssertEqual(restored.replyClassifierBackend, .openAICompatible)
      XCTAssertEqual(restored.replyClassifierOpenAIBaseURL, "https://api.example.com/v1")
      XCTAssertEqual(restored.replyClassifierOpenAIModel, "qwen2.5:0.5b")
      XCTAssertEqual(restored.replyClassifierDownloadSource, .hfMirror)
      XCTAssertEqual(restored.replyClassifierLocalModelPath, "/tmp/model.gguf")
    }
  }

  func testShortcutPersistenceDistinguishesClearedFromDefaultAndMigratesLegacyNextKey() throws {
    try withDefaults { defaults in
      defaults.set(true, forKey: "work.nextKey")
      let settings = SettingsStore(defaults: defaults)
      XCTAssertEqual(settings.launcherShortcut, .defaultLauncher)
      XCTAssertEqual(settings.workCenterShortcut, .defaultWorkCenter)
      XCTAssertEqual(settings.nextWorkShortcut, .defaultNextWork)
      XCTAssertEqual(settings.modeSwitchShortcut, .defaultModeSwitch)

      var notifications = 0
      let token = NotificationCenter.default.addObserver(
        forName: SettingsStore.shortcutsDidChangeNotification,
        object: settings,
        queue: nil
      ) { _ in
        notifications += 1
      }
      defer { NotificationCenter.default.removeObserver(token) }

      settings.launcherShortcut = nil
      settings.workCenterShortcut = KeyShortcut(keyCode: 49, modifiers: .option)
      settings.nextWorkShortcut = nil
      settings.modeSwitchShortcut = KeyShortcut(keyCode: 48, modifiers: .option)
      XCTAssertEqual(notifications, 4)
      XCTAssertFalse(defaults.bool(forKey: "work.nextKey"))

      let restored = SettingsStore(defaults: defaults)
      XCTAssertNil(restored.launcherShortcut)
      XCTAssertEqual(
        restored.workCenterShortcut, KeyShortcut(keyCode: 49, modifiers: .option))
      XCTAssertNil(restored.nextWorkShortcut)
      XCTAssertEqual(restored.modeSwitchShortcut, KeyShortcut(keyCode: 48, modifiers: .option))
    }
  }

  func testAntigravityNavigationModeDefaultsPersistsAndNotifies() throws {
    try withDefaults { defaults in
      let settings = SettingsStore(defaults: defaults)
      XCTAssertEqual(settings.antigravityNavigationMode, .fullWithSearch)

      var notifications = 0
      let token = NotificationCenter.default.addObserver(
        forName: SettingsStore.antigravityNavigationModeDidChangeNotification,
        object: settings,
        queue: nil
      ) { _ in
        notifications += 1
      }
      defer { NotificationCenter.default.removeObserver(token) }

      settings.antigravityNavigationMode = .windowAndSidebar
      XCTAssertEqual(notifications, 1)
      XCTAssertEqual(
        SettingsStore(defaults: defaults).antigravityNavigationMode, .windowAndSidebar)

      // Redundant assignment does not notify
      settings.antigravityNavigationMode = .windowAndSidebar
      XCTAssertEqual(notifications, 1)

      settings.antigravityNavigationMode = .appOnly
      XCTAssertEqual(notifications, 2)
      XCTAssertEqual(SettingsStore(defaults: defaults).antigravityNavigationMode, .appOnly)

      // Unknown persisted value falls back to default
      defaults.set("unknown_mode", forKey: SettingsStore.antigravityNavigationModeKey)
      XCTAssertEqual(
        SettingsStore(defaults: defaults).antigravityNavigationMode, .fullWithSearch)
    }
  }

  private func withDefaults(_ body: (UserDefaults) -> Void) throws {
    let suiteName = "WinnowTests.SettingsStore.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    body(defaults)
  }
}
