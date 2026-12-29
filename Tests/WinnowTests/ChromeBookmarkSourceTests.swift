import Foundation
import XCTest

@testable import Winnow

final class ChromeBookmarkSourceTests: XCTestCase {
  private var directory: URL!
  private var profileDirectory: URL!
  private var source: ChromeBookmarkSource!

  override func setUpWithError() throws {
    directory =
      FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .resolvingSymlinksInPath()
      .standardizedFileURL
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

  func testRecognizesOnlyChromeDataDirectories() throws {
    XCTAssertTrue(ChromeBookmarkSource.isChromeDataDirectory(directory))
    XCTAssertFalse(
      ChromeBookmarkSource.isChromeDataDirectory(directory.deletingLastPathComponent()))
    XCTAssertFalse(ChromeBookmarkSource.isChromeDataDirectory(profileDirectory))
  }

  func testChromeDirectoryPickerNameDoesNotDependOnFileAccess() {
    XCTAssertTrue(
      ChromeBookmarkSource.hasChromeDirectoryName(
        URL(fileURLWithPath: "/Users/example/Library/Application Support/Google/Chrome")))
    XCTAssertFalse(
      ChromeBookmarkSource.hasChromeDirectoryName(
        URL(fileURLWithPath: "/Applications/Google Chrome.app")))
    XCTAssertFalse(
      ChromeBookmarkSource.hasChromeDirectoryName(
        URL(fileURLWithPath: "/Users/example/Library/Application Support/Google")))
  }

  func testRejectsSymlinkedProfileDirectoryOutsideChromeData() throws {
    let linkedProfile = directory.appendingPathComponent("Linked", isDirectory: true)
    let outsideProfile = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: outsideProfile) }
    try FileManager.default.createDirectory(
      at: outsideProfile,
      withIntermediateDirectories: true
    )
    try write(
      bookmarks([bookmark("https://example.com", title: "例子")]),
      name: "AccountBookmarks",
      base: outsideProfile
    )
    try write(
      ["profile": ["info_cache": ["Linked": ["name": "Linked"]]]],
      name: "Local State",
      base: directory
    )
    try FileManager.default.createSymbolicLink(
      at: linkedProfile,
      withDestinationURL: outsideProfile
    )

    XCTAssertFalse(ChromeBookmarkSource.isChromeDataDirectory(linkedProfile))
    XCTAssertThrowsError(try source.discoverProfiles())
    XCTAssertFalse(source.scan(includeBackups: false).errors.isEmpty)
  }

  func testRejectsRootDirectoryReplacedBySymlinkAfterGrant() throws {
    let movedDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let replacementDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: movedDirectory)
      try? FileManager.default.removeItem(at: replacementDirectory)
    }
    try FileManager.default.moveItem(at: directory, to: movedDirectory)
    try FileManager.default.createDirectory(
      at: replacementDirectory,
      withIntermediateDirectories: true
    )
    try FileManager.default.createSymbolicLink(
      at: directory,
      withDestinationURL: replacementDirectory
    )

    let scan = source.scan(includeBackups: false)

    XCTAssertTrue(scan.sites.isEmpty)
    XCTAssertFalse(scan.errors.isEmpty)
  }

  func testRejectsSymlinkedBookmarkFileOutsideChromeData() throws {
    let outsideDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: outsideDirectory) }
    try FileManager.default.createDirectory(
      at: outsideDirectory,
      withIntermediateDirectories: true
    )
    let outsideBookmarks = outsideDirectory.appendingPathComponent("AccountBookmarks")
    try write(
      bookmarks([bookmark("https://example.com", title: "例子")]),
      name: "AccountBookmarks",
      base: outsideDirectory
    )
    try FileManager.default.createSymbolicLink(
      at: profileDirectory.appendingPathComponent("AccountBookmarks"),
      withDestinationURL: outsideBookmarks
    )

    let scan = source.scan(includeBackups: false)

    XCTAssertTrue(scan.sites.isEmpty)
    XCTAssertTrue(scan.errors.contains { $0.contains("AccountBookmarks") })
  }

  func testUnreadableBookmarkFileIsReportedInsteadOfTreatedAsMissing() throws {
    let bookmarksURL = profileDirectory.appendingPathComponent("AccountBookmarks")
    try write(bookmarks([bookmark("https://example.com", title: "例子")]), name: "AccountBookmarks")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000],
      ofItemAtPath: bookmarksURL.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600],
        ofItemAtPath: bookmarksURL.path)
    }

    let scan = source.scan(includeBackups: false)

    XCTAssertTrue(scan.sites.isEmpty)
    XCTAssertTrue(scan.errors.contains { $0.contains("AccountBookmarks") })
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
    let primaryOnly = source.scan(includeBackups: false)
    XCTAssertTrue(primaryOnly.sites.isEmpty)
    XCTAssertEqual(primaryOnly.profiles.first?.backupCount, 0)
    let preview = source.scan(includeBackups: false, previewBackups: true)
    XCTAssertTrue(preview.sites.isEmpty)
    XCTAssertEqual(preview.profiles.first?.backupCount, 1)
    XCTAssertEqual(preview.profiles.first?.usedBackup, false)
    let imported = source.scan(includeBackups: true)
    XCTAssertEqual(imported.sites.count, 1)
    XCTAssertEqual(imported.sites.first?.source, .chromeBookmarkBackup)
    XCTAssertEqual(imported.profiles.first?.usedBackup, true)
  }

  func testCorruptBackupDoesNotFailPrimaryAccess() throws {
    try write(bookmarks([]), name: "Bookmarks")
    try Data("invalid".utf8).write(
      to: profileDirectory.appendingPathComponent("Bookmarks.bak"))

    let primary = source.scan(includeBackups: false)
    XCTAssertTrue(primary.errors.isEmpty)

    let preview = source.scan(includeBackups: false, previewBackups: true)
    XCTAssertTrue(preview.errors.isEmpty)
    XCTAssertEqual(preview.profiles.first?.backupCount, 0)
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

  func testEgoLiteDirectoryNameMatchingAndScanning() throws {
    let chromeURL = URL(fileURLWithPath: "/Users/example/Library/Application Support/Google/Chrome")
    let egoURL = URL(
      fileURLWithPath: "/Users/example/Library/Application Support/Citro Labs/ego lite")
    let wrongURL = URL(fileURLWithPath: "/Users/example/Library/Application Support/Citro Labs")

    XCTAssertTrue(ChromiumBookmarkBrowser.egoLite.matchesDirectoryName(egoURL))
    XCTAssertFalse(ChromiumBookmarkBrowser.egoLite.matchesDirectoryName(chromeURL))
    XCTAssertFalse(ChromiumBookmarkBrowser.egoLite.matchesDirectoryName(wrongURL))
    XCTAssertTrue(ChromeBookmarkSource.hasDirectoryName(egoURL, for: .egoLite))
    XCTAssertFalse(ChromeBookmarkSource.hasDirectoryName(egoURL, for: .chrome))

    let egoRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathComponent("ego lite", isDirectory: true)
      .resolvingSymlinksInPath()
      .standardizedFileURL
    defer { try? FileManager.default.removeItem(at: egoRoot.deletingLastPathComponent()) }
    let profile1 = egoRoot.appendingPathComponent("Profile 1", isDirectory: true)
    let egoAuth = egoRoot.appendingPathComponent("Ego Auth", isDirectory: true)
    try FileManager.default.createDirectory(at: profile1, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: egoAuth, withIntermediateDirectories: true)
    try write(
      [
        "profile": [
          "info_cache": [
            "Profile 1": ["name": "James"],
            "Ego Auth": ["name": "Your ego"],
          ]
        ]
      ],
      name: "Local State",
      base: egoRoot
    )
    try write(
      bookmarks([bookmark("https://erp.tourmind.cn:8088/superset/welcome/", title: "Superset BI")]),
      name: "Bookmarks",
      base: profile1
    )

    let egoSource = ChromeBookmarkSource(chromeDirectory: egoRoot, browserName: "ego lite")
    let scan = egoSource.scan(includeBackups: false)
    XCTAssertTrue(scan.errors.isEmpty)
    XCTAssertEqual(scan.sites.map(\.title), ["Superset BI"])

    try write([:], name: "Local State", base: egoRoot)
    let invalidScan = egoSource.scan(includeBackups: false)
    XCTAssertTrue(invalidScan.errors.contains { $0.contains("ego lite") })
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
