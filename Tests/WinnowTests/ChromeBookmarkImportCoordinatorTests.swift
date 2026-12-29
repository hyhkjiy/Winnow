import XCTest

@testable import Winnow

@MainActor
final class ChromeBookmarkImportCoordinatorTests: XCTestCase {
  func testCancellingDirectorySelectionDoesNothing() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = SettingsStore(defaults: try makeDefaults())
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)
    let coordinator = ChromeBookmarkImportCoordinator(siteLibrary: library)
    var reported: ChromeBookmarkImportOutcome?

    coordinator.run(
      using: ChromeBookmarkImportPrompts(
        selectDirectory: { _ in nil },
        confirmBackupUse: { _, _ in
          XCTFail("No backup choice should be requested")
          return false
        },
        report: { reported = $0 }
      )
    )

    XCTAssertNil(reported)
    XCTAssertNil(library.chromeBookmarkDirectoryURL)
    XCTAssertFalse(FileManager.default.fileExists(atPath: settings.siteCatalogURL.path))
  }

  func testImportFromSelectedDirectoryPersistsCatalog() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let chromeDirectory = try makeChromeDirectory(
      in: root,
      profileName: "Default",
      primaryTitle: "Example",
      primaryURL: "https://example.com"
    )
    let settings = SettingsStore(defaults: try makeDefaults())
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)
    let coordinator = ChromeBookmarkImportCoordinator(siteLibrary: library)
    var reported: ChromeBookmarkImportOutcome?

    coordinator.run(
      using: ChromeBookmarkImportPrompts(
        selectDirectory: { _ in chromeDirectory },
        confirmBackupUse: { _, _ in false },
        report: { reported = $0 }
      )
    )

    guard case .imported(let summary) = reported else {
      return XCTFail("Expected a successful import, got \(String(describing: reported))")
    }
    XCTAssertEqual(summary.added, 1)
    XCTAssertEqual(library.chromeBookmarkDirectoryURL, chromeDirectory)
    let catalog = try JSONDecoder().decode(
      SiteCatalog.self,
      from: Data(contentsOf: settings.siteCatalogURL)
    )
    XCTAssertEqual(catalog.sites.first?.title, "Example")
  }

  func testBackupConfirmationControlsWhetherBackupBookmarksAreImported() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let chromeDirectory = try makeChromeDirectory(
      in: root,
      profileName: "Default",
      backupTitle: "Backup Site",
      backupURL: "https://backup.example"
    )
    let settings = SettingsStore(defaults: try makeDefaults())
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    settings.chromeBookmarkDirectoryURL = chromeDirectory
    let library = SiteLibrary(settings: settings)
    let coordinator = ChromeBookmarkImportCoordinator(siteLibrary: library)
    var reported: ChromeBookmarkImportOutcome?
    var backupPrompt: (count: Int, details: [String])?

    coordinator.run(
      using: ChromeBookmarkImportPrompts(
        selectDirectory: { _ in
          XCTFail("The directory is already granted")
          return nil
        },
        confirmBackupUse: { count, details in
          backupPrompt = (count, details)
          return true
        },
        report: { reported = $0 }
      )
    )

    XCTAssertEqual(backupPrompt?.count, 1)
    XCTAssertEqual(backupPrompt?.details.count, 1)
    guard case .imported(let summary) = reported else {
      return XCTFail("Expected a successful import, got \(String(describing: reported))")
    }
    XCTAssertEqual(summary.added, 1)
    XCTAssertEqual(summary.usedBackups, 1)
    let catalog = try JSONDecoder().decode(
      SiteCatalog.self,
      from: Data(contentsOf: settings.siteCatalogURL)
    )
    XCTAssertEqual(catalog.sites.first?.title, "Backup Site")
  }

  func testInvalidDirectoryIsReportedAndNotPersisted() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let invalidDirectory = root.appendingPathComponent("Not Chrome", isDirectory: true)
    try FileManager.default.createDirectory(
      at: invalidDirectory,
      withIntermediateDirectories: true
    )
    let settings = SettingsStore(defaults: try makeDefaults())
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)
    let coordinator = ChromeBookmarkImportCoordinator(siteLibrary: library)
    var reported: ChromeBookmarkImportOutcome?

    coordinator.run(
      using: ChromeBookmarkImportPrompts(
        selectDirectory: { _ in invalidDirectory },
        confirmBackupUse: { _, _ in false },
        report: { reported = $0 }
      )
    )

    guard case .failed = reported else {
      return XCTFail("Expected a failure, got \(String(describing: reported))")
    }
    XCTAssertNil(library.chromeBookmarkDirectoryURL)
    XCTAssertNil(settings.chromeBookmarkDirectoryURL)
  }

  func testImportFromEgoLitePersistsCatalogIndependentlyOfChrome() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let egoDirectory = root.appendingPathComponent("ego lite", isDirectory: true)
    let profileDirectory = egoDirectory.appendingPathComponent("Profile 1", isDirectory: true)
    try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
    try JSONSerialization.data(
      withJSONObject: ["profile": ["info_cache": ["Profile 1": ["name": "James"]]]]
    ).write(to: egoDirectory.appendingPathComponent("Local State"))
    try writeBookmarks(
      title: "Superset BI",
      url: "https://erp.tourmind.cn:8088/superset/welcome/",
      to: profileDirectory.appendingPathComponent("Bookmarks")
    )
    let resolvedEgo = egoDirectory.resolvingSymlinksInPath().standardizedFileURL

    let settings = SettingsStore(defaults: try makeDefaults())
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)
    let coordinator = ChromeBookmarkImportCoordinator(siteLibrary: library)
    var reported: ChromeBookmarkImportOutcome?

    coordinator.run(
      for: .egoLite,
      using: ChromeBookmarkImportPrompts(
        selectDirectory: { _ in resolvedEgo },
        confirmBackupUse: { _, _ in false },
        report: { reported = $0 }
      )
    )

    guard case .imported(let summary) = reported else {
      return XCTFail("Expected a successful import, got \(String(describing: reported))")
    }
    XCTAssertEqual(summary.added, 1)
    XCTAssertNil(library.bookmarkDirectoryURL(for: .chrome))
    XCTAssertEqual(library.bookmarkDirectoryURL(for: .egoLite), resolvedEgo)
    XCTAssertTrue(library.isBookmarkBrowserEnabled(.egoLite))
    let catalog = try JSONDecoder().decode(
      SiteCatalog.self,
      from: Data(contentsOf: settings.siteCatalogURL)
    )
    XCTAssertEqual(catalog.sites.first?.title, "Superset BI")
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func makeDefaults() throws -> UserDefaults {
    try XCTUnwrap(UserDefaults(suiteName: "WinnowTests.ChromeImport.\(UUID().uuidString)"))
  }

  private func makeChromeDirectory(
    in root: URL,
    profileName: String,
    primaryTitle: String? = nil,
    primaryURL: String? = nil,
    backupTitle: String? = nil,
    backupURL: String? = nil
  ) throws -> URL {
    let chromeDirectory = root.appendingPathComponent("Chrome", isDirectory: true)
    let profileDirectory = chromeDirectory.appendingPathComponent(
      profileName,
      isDirectory: true
    )
    try FileManager.default.createDirectory(
      at: profileDirectory,
      withIntermediateDirectories: true
    )
    try JSONSerialization.data(
      withJSONObject: ["profile": ["info_cache": [profileName: ["name": profileName]]]]
    ).write(to: chromeDirectory.appendingPathComponent("Local State"))

    if let primaryTitle, let primaryURL {
      try writeBookmarks(
        title: primaryTitle,
        url: primaryURL,
        to: profileDirectory.appendingPathComponent("Bookmarks")
      )
    }
    if let backupTitle, let backupURL {
      try writeBookmarks(
        title: backupTitle,
        url: backupURL,
        to: profileDirectory.appendingPathComponent("Bookmarks.bak")
      )
    }
    return chromeDirectory.resolvingSymlinksInPath().standardizedFileURL
  }

  private func writeBookmarks(title: String, url: String, to destination: URL) throws {
    try JSONSerialization.data(
      withJSONObject: [
        "roots": [
          "bookmark_bar": [
            "type": "folder",
            "name": "Bookmarks Bar",
            "children": [
              ["type": "url", "name": title, "url": url]
            ],
          ]
        ]
      ]
    ).write(to: destination)
  }
}
