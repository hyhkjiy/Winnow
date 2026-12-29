import XCTest

@testable import Winnow

final class SiteLibraryTests: XCTestCase {
  func testMergeOnlyFillsEmptyFieldsAndDeduplicatesBookmarks() {
    let existing = SiteItem(
      id: "mine",
      title: "My GitHub",
      url: "https://github.com",
      aliases: ["gh"],
      group: "Work",
      keywords: ["code"],
      source: .user)
    let imported = SiteItem(
      id: "chrome",
      title: "GitHub: Let's build from here",
      url: "https://github.com/",
      aliases: ["github"],
      group: "Bookmarks Bar / Dev",
      keywords: ["git"],
      source: .chromeBookmark)
    let duplicate = SiteItem(
      id: "chrome-2",
      title: "Duplicate",
      url: "https://github.com",
      source: .chromeBookmarkBackup)

    let result = SiteCatalogMerger.merge(imported: [imported, duplicate], into: [existing])

    XCTAssertEqual(result.added, 0)
    XCTAssertEqual(result.updated, 0)
    XCTAssertEqual(result.sites, [existing])
  }

  func testMergeAddsNewSitesAndFillsBlankImportedFields() {
    let existing = SiteItem(
      id: "mine",
      title: "",
      url: "https://example.com",
      source: .user)
    let correspondingBookmark = SiteItem(
      id: "chrome",
      title: "Example",
      url: "https://example.com/",
      group: "Bookmarks Bar",
      source: .chromeBookmark)
    let fresh = SiteItem(
      id: "fresh",
      title: "Fresh",
      url: "https://fresh.example",
      source: .chromeBookmark)

    let result = SiteCatalogMerger.merge(
      imported: [correspondingBookmark, fresh], into: [existing])

    XCTAssertEqual(result.added, 1)
    XCTAssertEqual(result.updated, 1)
    XCTAssertEqual(result.sites[0].title, "Example")
    XCTAssertEqual(result.sites[0].source, .user)
    XCTAssertEqual(result.sites[0].group, "Bookmarks Bar")
    XCTAssertEqual(result.sites[1].id, "fresh")
  }

  @MainActor
  func testLoadDoesNotScanChromeUntilDirectoryIsGranted() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let chromeDirectory = try makeChromeDirectory(in: root)

    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)

    library.load()
    XCTAssertEqual(library.chromeBookmarkAccessState, .notGranted)
    XCTAssertFalse(library.sites.contains { $0.title == "Boat · 知舟" })

    try library.setChromeBookmarkDirectory(chromeDirectory)

    XCTAssertEqual(library.chromeBookmarkAccessState, .available)
    XCTAssertEqual(library.chromeBookmarkDirectoryURL, chromeDirectory)
    XCTAssertEqual(settings.chromeBookmarkDirectoryURL, chromeDirectory)
    let site = try XCTUnwrap(library.sites.first { $0.title == "Boat · 知舟" })
    XCTAssertEqual(site.url, "http://101.96.234.238:8087/#/port")
    XCTAssertEqual(site.group, "Bookmarks Bar / My Products")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: settings.siteCatalogURL.path),
      "Live bookmark scans must stay in memory; only an explicit import persists the catalog.")
  }

  @MainActor
  func testPersistedChromeDirectoryIsRestoredOnLoad() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let chromeDirectory = try makeChromeDirectory(in: root)
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    settings.chromeBookmarkDirectoryURL = chromeDirectory

    let library = SiteLibrary(settings: settings)
    library.load()

    XCTAssertEqual(library.chromeBookmarkDirectoryURL, chromeDirectory)
    XCTAssertEqual(library.chromeBookmarkAccessState, .available)
    XCTAssertTrue(library.sites.contains { $0.title == "Boat · 知舟" })
  }

  @MainActor
  func testReloadSkipsParsingWhenSourcesUnchangedAndPicksUpChanges() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let chromeDirectory = try makeChromeDirectory(in: root)
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    settings.chromeBookmarkDirectoryURL = chromeDirectory

    let library = SiteLibrary(settings: settings)
    var publishCount = 0
    library.onSitesChanged = { _, _ in publishCount += 1 }
    library.load()
    XCTAssertEqual(publishCount, 1)

    library.reload()
    XCTAssertEqual(publishCount, 1, "来源文件未变化时 reload 不应重新解析和发布")

    try JSONSiteStore(
      catalogURL: settings.siteCatalogURL,
      usageURL: root.appendingPathComponent("unused-usage.json")
    ).saveCatalog(
      SiteCatalog(sites: [SiteItem(id: "new", title: "New Site", url: "https://new.example/")]))
    library.reload()
    XCTAssertEqual(publishCount, 2)
    XCTAssertTrue(library.sites.contains { $0.title == "New Site" })
  }

  @MainActor
  func testInvalidChromeDirectoryIsRejectedWithoutPersisting() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let invalidDirectory = root.appendingPathComponent("Not Chrome", isDirectory: true)
    try FileManager.default.createDirectory(
      at: invalidDirectory,
      withIntermediateDirectories: true
    )
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)

    XCTAssertThrowsError(try library.setChromeBookmarkDirectory(invalidDirectory))

    XCTAssertNil(library.chromeBookmarkDirectoryURL)
    XCTAssertNil(settings.chromeBookmarkDirectoryURL)
  }

  @MainActor
  func testSwitchingChromeDirectoryDropsPreviousLiveBookmarksBeforeImport() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let firstDirectory = try makeChromeDirectory(
      in: root, name: "Chrome A", title: "First", url: "https://first.example")
    let secondDirectory = try makeChromeDirectory(
      in: root, name: "Chrome B", title: "Second", url: "https://second.example")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)

    try library.setChromeBookmarkDirectory(firstDirectory)
    XCTAssertTrue(library.sites.contains { $0.title == "First" })

    try library.setChromeBookmarkDirectory(secondDirectory)
    XCTAssertFalse(library.sites.contains { $0.title == "First" })
    XCTAssertTrue(library.sites.contains { $0.title == "Second" })

    _ = try library.importChromeBookmarks(
      library.scanChromeBookmarks(includeBackups: false))
    let catalog = try JSONDecoder().decode(
      SiteCatalog.self,
      from: Data(contentsOf: settings.siteCatalogURL))
    XCTAssertFalse(catalog.sites.contains { $0.title == "First" })
    XCTAssertTrue(catalog.sites.contains { $0.title == "Second" })
  }

  @MainActor
  func testImportRejectsFailedScanAndDoesNotPersistStaleLiveBookmarks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let chromeDirectory = try makeChromeDirectory(in: root)
    let bookmarksURL =
      chromeDirectory
      .appendingPathComponent("Default", isDirectory: true)
      .appendingPathComponent("AccountBookmarks")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)

    try library.setChromeBookmarkDirectory(chromeDirectory)
    XCTAssertTrue(library.sites.contains { $0.title == "Boat · 知舟" })
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000],
      ofItemAtPath: bookmarksURL.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600],
        ofItemAtPath: bookmarksURL.path)
    }

    let scan = library.scanChromeBookmarks(includeBackups: false)

    XCTAssertFalse(scan.profiles.isEmpty)
    XCTAssertTrue(scan.sites.isEmpty)
    XCTAssertFalse(scan.errors.isEmpty)
    XCTAssertThrowsError(try library.importChromeBookmarks(scan))
    XCTAssertFalse(FileManager.default.fileExists(atPath: settings.siteCatalogURL.path))
  }

  @MainActor
  func testMultipleBookmarkBrowsersMergeDeduplicateAndToggleIndependently() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let chromeDirectory = try makeChromeDirectory(
      in: root, name: "Chrome", title: "Chrome Only", url: "https://chrome.example")
    let egoDirectory = try makeChromeDirectory(
      in: root, name: "ego lite", title: "Superset BI", url: "https://superset.example")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)

    try library.setBookmarkDirectory(chromeDirectory, for: .chrome)
    try library.setBookmarkDirectory(egoDirectory, for: .egoLite)

    XCTAssertTrue(library.isBookmarkBrowserEnabled(.chrome))
    XCTAssertTrue(library.isBookmarkBrowserEnabled(.egoLite))
    XCTAssertTrue(library.sites.contains { $0.title == "Chrome Only" })
    XCTAssertTrue(library.sites.contains { $0.title == "Superset BI" })

    // Importing ego lite must not drop live Chrome bookmarks from library.sites.
    let egoScan = library.scanBookmarks(for: .egoLite, includeBackups: false)
    _ = try library.importBookmarks(egoScan, from: .egoLite)
    XCTAssertTrue(library.sites.contains { $0.title == "Chrome Only" })
    XCTAssertTrue(library.sites.contains { $0.title == "Superset BI" })

    // Disabling Chrome drops Chrome live bookmarks while preserving directory and ego lite.
    library.setBookmarkBrowserEnabled(false, for: .chrome)
    XCTAssertEqual(library.bookmarkDirectoryURL(for: .chrome), chromeDirectory)
    XCTAssertFalse(library.isBookmarkBrowserEnabled(.chrome))
    XCTAssertFalse(library.sites.contains { $0.title == "Chrome Only" })
    XCTAssertTrue(library.sites.contains { $0.title == "Superset BI" })

    // Re-enabling Chrome restores live bookmarks without re-authorizing.
    library.setBookmarkBrowserEnabled(true, for: .chrome)
    XCTAssertTrue(library.sites.contains { $0.title == "Chrome Only" })
  }

  @MainActor
  func testReloadPicksUpEgoLiteChangesAndSkipsDisabledBrowser() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let egoDirectory = try makeChromeDirectory(
      in: root, name: "ego lite", title: "Initial", url: "https://initial.example")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let settings = SettingsStore(defaults: defaults)
    settings.siteCatalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(settings: settings)
    var publishCount = 0
    library.onSitesChanged = { _, _ in publishCount += 1 }

    try library.setBookmarkDirectory(egoDirectory, for: .egoLite)
    XCTAssertEqual(publishCount, 1)

    library.reload()
    XCTAssertEqual(publishCount, 1)

    let bookmarksURL = egoDirectory
      .appendingPathComponent("Default", isDirectory: true)
      .appendingPathComponent("AccountBookmarks")
    try JSONSerialization.data(
      withJSONObject: [
        "roots": [
          "bookmark_bar": [
            "type": "folder",
            "name": "Bookmarks Bar",
            "children": [
              ["type": "url", "name": "Updated", "url": "https://updated.example"]
            ],
          ]
        ]
      ]
    ).write(to: bookmarksURL)

    library.reload()
    XCTAssertEqual(publishCount, 2)
    XCTAssertTrue(library.sites.contains { $0.title == "Updated" })

    library.setBookmarkBrowserEnabled(false, for: .egoLite)
    XCTAssertEqual(publishCount, 3)
    XCTAssertFalse(library.sites.contains { $0.title == "Updated" })
    library.reload()
    XCTAssertEqual(publishCount, 3, "Disabled browser should not trigger reload")
  }

  private func makeChromeDirectory(
    in root: URL,
    name: String = "Chrome",
    title: String = "Boat · 知舟",
    url: String = "http://101.96.234.238:8087/#/port"
  ) throws -> URL {
    let chromeDirectory = root.appendingPathComponent(name, isDirectory: true)
    let profileDirectory = chromeDirectory.appendingPathComponent("Default", isDirectory: true)
    try FileManager.default.createDirectory(
      at: profileDirectory,
      withIntermediateDirectories: true
    )
    try JSONSerialization.data(
      withJSONObject: ["profile": ["info_cache": ["Default": ["name": "Default"]]]]
    ).write(to: chromeDirectory.appendingPathComponent("Local State"))
    try JSONSerialization.data(
      withJSONObject: [
        "roots": [
          "bookmark_bar": [
            "type": "folder",
            "name": "Bookmarks Bar",
            "children": [
              [
                "type": "folder",
                "name": "My Products",
                "children": [
                  [
                    "type": "url",
                    "name": title,
                    "url": url,
                  ]
                ],
              ]
            ],
          ]
        ]
      ]
    ).write(to: profileDirectory.appendingPathComponent("AccountBookmarks"))
    return chromeDirectory.resolvingSymlinksInPath().standardizedFileURL
  }
}
