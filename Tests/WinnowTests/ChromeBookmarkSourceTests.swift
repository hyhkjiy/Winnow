import Foundation
import XCTest

@testable import Winnow

final class ChromeBookmarkSourceTests: XCTestCase {
  private var directory: URL!
  private var profileDirectory: URL!
  private var source: ChromeBookmarkSource!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    profileDirectory = directory.appendingPathComponent("Profile 7", isDirectory: true)
    try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
    try write(
      ["profile": ["info_cache": ["Profile 7": ["name": "工作"]]]], name: "Local State",
      base: directory)
    source = ChromeBookmarkSource(chromeDirectory: directory)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: directory)
  }

  func testDiscoversOnlyProfilesListedInLocalState() throws {
    try FileManager.default.createDirectory(
      at: directory.appendingPathComponent("Default"), withIntermediateDirectories: true)
    XCTAssertEqual(
      try source.discoverProfiles(), [ChromeProfile(name: "工作", directory: profileDirectory)])
  }

  func testFiltersNormalizesDeduplicatesAndPreservesFolderPath() throws {
    try write(
      bookmarks([
        [
          "type": "folder", "name": "工具",
          "children": [
            bookmark("HTTPS://Example.COM:443#first", title: ""),
            bookmark("https://example.com/", title: "重复"),
            bookmark("file:///tmp/local", title: "本地"),
            bookmark("chrome://settings", title: "设置"),
          ],
        ]
      ]), name: "Bookmarks")
    let scan = source.scan(includeBackups: false)
    let site = try XCTUnwrap(scan.sites.first)
    XCTAssertEqual(scan.sites.count, 1)
    XCTAssertEqual(site.title, "example.com")
    XCTAssertEqual(site.url, "https://example.com/")
    XCTAssertEqual(site.group, "书签栏 / 工具")
    XCTAssertEqual(site.source, .chromeBookmark)
    XCTAssertEqual(site.id, source.scan(includeBackups: false).sites.first?.id)
    XCTAssertTrue(scan.errors.isEmpty)
  }

  func testBackupRequiresOptInAndIsCountedForEmptyPrimary() throws {
    try write(bookmarks([]), name: "Bookmarks")
    try write(bookmarks([bookmark("https://backup.example", title: "备份")]), name: "Bookmarks.bak")
    let preview = source.scan(includeBackups: false)
    XCTAssertTrue(preview.sites.isEmpty)
    XCTAssertEqual(preview.profiles.first?.backupCount, 1)
    XCTAssertEqual(preview.profiles.first?.usedBackup, false)
    let imported = source.scan(includeBackups: true)
    XCTAssertEqual(imported.sites.count, 1)
    XCTAssertEqual(imported.sites.first?.source, .chromeBookmarkBackup)
    XCTAssertEqual(imported.profiles.first?.usedBackup, true)
  }

  func testReadsAccountBookmarksWhenLocalBookmarksAreEmpty() throws {
    try write(bookmarks([]), name: "Bookmarks")
    try write(
      bookmarks([
        [
          "type": "folder", "name": "My Products",
          "children": [
            bookmark("http://101.96.234.238:8087/#/port", title: "Boat · 知舟")
          ],
        ]
      ]), name: "AccountBookmarks")

    let scan = source.scan(includeBackups: false)
    let site = try XCTUnwrap(scan.sites.first)
    XCTAssertEqual(scan.profiles.first?.primaryCount, 1)
    XCTAssertEqual(scan.profiles.first?.usedBackup, false)
    XCTAssertEqual(site.title, "Boat · 知舟")
    XCTAssertEqual(site.url, "http://101.96.234.238:8087/#/port")
    XCTAssertEqual(site.group, "书签栏 / My Products")
  }

  func testMergesLocalAndAccountBookmarksWithoutDuplicates() throws {
    try write(bookmarks([bookmark("https://local.example", title: "本地")]), name: "Bookmarks")
    try write(
      bookmarks([
        bookmark("https://local.example/", title: "账户重复"),
        bookmark("https://account.example", title: "账户"),
      ]), name: "AccountBookmarks")

    let scan = source.scan(includeBackups: false)
    XCTAssertEqual(
      scan.sites.map(\.url), ["https://local.example/", "https://account.example/"])
    XCTAssertEqual(scan.sites.map(\.title), ["本地", "账户"])
  }

  func testMalformedPrimaryFallsBackButValidPrimaryWins() throws {
    try Data("invalid".utf8).write(to: profileDirectory.appendingPathComponent("Bookmarks"))
    try write(bookmarks([bookmark("https://backup.example", title: "备份")]), name: "Bookmarks.bak")
    let fallback = source.scan(includeBackups: true)
    XCTAssertEqual(fallback.profiles.first?.usedBackup, true)
    XCTAssertFalse(fallback.errors.isEmpty)
    try write(bookmarks([bookmark("https://primary.example", title: "主文件")]), name: "Bookmarks")
    let primary = source.scan(includeBackups: true)
    XCTAssertEqual(primary.sites.first?.url, "https://primary.example/")
    XCTAssertEqual(primary.profiles.first?.usedBackup, false)
    XCTAssertEqual(primary.profiles.first?.backupCount, 1)
  }

  func testScanningDoesNotModifyContentsOrModificationDates() throws {
    try write(bookmarks([bookmark("https://primary.example", title: "主文件")]), name: "Bookmarks")
    try write(
      bookmarks([bookmark("https://account.example", title: "账户")]), name: "AccountBookmarks")
    try write(bookmarks([bookmark("https://backup.example", title: "备份")]), name: "Bookmarks.bak")
    let files = [
      directory.appendingPathComponent("Local State"),
      profileDirectory.appendingPathComponent("Bookmarks"),
      profileDirectory.appendingPathComponent("AccountBookmarks"),
      profileDirectory.appendingPathComponent("Bookmarks.bak"),
    ]
    let before = try files.map {
      (
        try Data(contentsOf: $0),
        try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      )
    }
    _ = source.scan(includeBackups: false)
    _ = source.scan(includeBackups: true)
    for (index, file) in files.enumerated() {
      XCTAssertEqual(try Data(contentsOf: file), before[index].0)
      XCTAssertEqual(
        try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
        before[index].1)
    }
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: profileDirectory.path).sorted(),
      ["AccountBookmarks", "Bookmarks", "Bookmarks.bak"])
  }

  func testDeduplicatesAcrossProfilesAndKeepsStableIdentifiers() throws {
    let second = directory.appendingPathComponent("Profile 8")
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    try write(
      ["profile": ["info_cache": ["Profile 7": ["name": "工作"], "Profile 8": ["name": "个人"]]]],
      name: "Local State", base: directory)
    let document = bookmarks([bookmark("https://example.com", title: "例子")])
    try write(document, name: "Bookmarks")
    try write(document, name: "Bookmarks.bak", base: second)
    let scan = source.scan(includeBackups: true)
    XCTAssertEqual(scan.profiles.count, 2)
    XCTAssertEqual(scan.sites.count, 1)
    XCTAssertEqual(scan.profiles[0].sites.first?.id, scan.profiles[1].sites.first?.id)
    XCTAssertEqual(scan.profiles[1].usedBackup, true)
  }

  func testInvalidLocalStateReportsFailureWithoutGuessingDefaultProfile() throws {
    try write([:], name: "Local State", base: directory)
    XCTAssertThrowsError(try source.discoverProfiles())
    let scan = source.scan(includeBackups: true)
    XCTAssertTrue(scan.profiles.isEmpty)
    XCTAssertTrue(scan.sites.isEmpty)
    XCTAssertFalse(scan.errors.isEmpty)
  }

  private func bookmark(_ url: String, title: String) -> [String: Any] {
    ["type": "url", "name": title, "url": url]
  }

  private func bookmarks(_ children: [[String: Any]]) -> [String: Any] {
    ["roots": ["bookmark_bar": ["type": "folder", "name": "书签栏", "children": children]]]
  }

  private func write(_ value: [String: Any], name: String, base: URL? = nil) throws {
    try JSONSerialization.data(withJSONObject: value).write(
      to: (base ?? profileDirectory).appendingPathComponent(name))
  }
}
