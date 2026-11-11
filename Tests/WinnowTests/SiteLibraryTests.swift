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
  func testLoadMergesLiveAccountBookmarksWithoutPersistingCatalog() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let chromeDirectory = root.appendingPathComponent("Chrome", isDirectory: true)
    let profileDirectory = chromeDirectory.appendingPathComponent("Default", isDirectory: true)
    try FileManager.default.createDirectory(
      at: profileDirectory, withIntermediateDirectories: true)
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
                    "name": "Boat · 知舟",
                    "url": "http://101.96.234.238:8087/#/port",
                  ]
                ],
              ]
            ],
          ]
        ]
      ]
    ).write(to: profileDirectory.appendingPathComponent("AccountBookmarks"))

    let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
    let preferences = SiteStoragePreferences(defaults: defaults)
    preferences.catalogURL = root.appendingPathComponent("sites.json")
    let library = SiteLibrary(
      preferences: preferences,
      chromeSource: ChromeBookmarkSource(chromeDirectory: chromeDirectory))

    library.load()

    let site = try XCTUnwrap(library.sites.first { $0.title == "Boat · 知舟" })
    XCTAssertEqual(site.url, "http://101.96.234.238:8087/#/port")
    XCTAssertEqual(site.group, "Bookmarks Bar / My Products")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: preferences.catalogURL.path),
      "Live bookmark scans must stay in memory; only an explicit import persists the catalog.")
  }
}
