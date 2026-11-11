import Foundation
import XCTest

@testable import Winnow

final class JSONSiteStoreTests: XCTestCase {
  private var directory: URL!
  private var store: JSONSiteStore!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    store = JSONSiteStore(
      catalogURL: directory.appendingPathComponent("sites.json"),
      usageURL: directory.appendingPathComponent("usage.json")
    )
  }

  override func tearDownWithError() throws {
    if FileManager.default.fileExists(atPath: directory.path) {
      try FileManager.default.removeItem(at: directory)
    }
  }

  func testMissingFilesDoNotCreateDirectory() {
    XCTAssertEqual(store.loadCatalog().source, .missing)
    XCTAssertNil(store.loadCatalog().warning)
    XCTAssertFalse(store.loadCatalog().failed)
    XCTAssertFalse(store.loadUsage().failed)
    XCTAssertTrue(store.loadUsage().usages.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
  }

  func testSaveRoundTripAndPreviousVersionBackup() throws {
    let original = SiteCatalog(sites: [SiteItem(title: "Example", url: "https://example.com/")])
    try store.saveCatalog(original)
    XCTAssertEqual(store.loadCatalog().catalog, original)
    try store.saveCatalog(SiteCatalog())
    try Data("broken".utf8).write(to: store.catalogURL)
    let result = store.loadCatalog()
    XCTAssertEqual(result.source, .backup)
    XCTAssertFalse(result.failed)
    XCTAssertEqual(result.catalog, original)
    XCTAssertNotNil(result.warning)
    XCTAssertEqual(try Data(contentsOf: store.catalogURL), Data("broken".utf8))
    let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    XCTAssertEqual(Set(files), Set(["sites.json", "sites.json.bak"]))
  }

  func testBothInvalidFilesReturnWarningWithoutOverwriting() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let broken = Data("invalid".utf8)
    try broken.write(to: store.catalogURL)
    try broken.write(to: store.catalogURL.appendingPathExtension("bak"))
    let result = store.loadCatalog()
    XCTAssertTrue(result.catalog.sites.isEmpty)
    XCTAssertEqual(result.source, .missing)
    XCTAssertTrue(result.failed)
    XCTAssertNotNil(result.warning)
    XCTAssertEqual(try Data(contentsOf: store.catalogURL), broken)
    XCTAssertEqual(try Data(contentsOf: store.catalogURL.appendingPathExtension("bak")), broken)
  }

  func testUsageHasVersionAndFallsBackToBackup() throws {
    let usage = ["example": SiteUsage(openCount: 3, lastOpenedAt: Date(timeIntervalSince1970: 123))]
    try store.saveUsage(usage)
    XCTAssertEqual(store.loadUsage().usages, usage)
    let json = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: store.usageURL)) as? [String: Any]
    )
    XCTAssertEqual(json["version"] as? Int, 1)
    try store.saveUsage([:])
    try Data().write(to: store.usageURL)
    XCTAssertEqual(store.loadUsage().source, .backup)
    XCTAssertEqual(store.loadUsage().usages, usage)
  }

  func testSavingAfterBackupRecoveryPreservesTheReadableBackup() throws {
    let recovered = SiteCatalog(sites: [
      SiteItem(title: "Recovered", url: "https://example.com/")
    ])
    let replacement = SiteCatalog(sites: [
      SiteItem(title: "Replacement", url: "https://openai.com/")
    ])
    try store.saveCatalog(recovered)
    try FileManager.default.copyItem(
      at: store.catalogURL,
      to: store.catalogURL.appendingPathExtension("bak"))
    try Data("broken".utf8).write(to: store.catalogURL)

    try store.saveCatalog(replacement)

    let decoder = JSONDecoder()
    let backup = try decoder.decode(
      SiteCatalog.self,
      from: Data(contentsOf: store.catalogURL.appendingPathExtension("bak")))
    XCTAssertEqual(backup, recovered)
    XCTAssertEqual(store.loadCatalog().catalog, replacement)
  }

  func testURLNormalization() {
    XCTAssertEqual(
      URLNormalizer.normalized("HTTPS://Example.COM:443#section"), "https://example.com/")
    XCTAssertEqual(
      URLNormalizer.normalized("http://EXAMPLE.com:80/a?q=one#x"), "http://example.com/a?q=one")
    XCTAssertEqual(
      URLNormalizer.normalized("https://example.com/app#/port"),
      "https://example.com/app#/port")
    XCTAssertEqual(
      URLNormalizer.normalized("https://example.com/app#!/port"),
      "https://example.com/app#!/port")
    XCTAssertEqual(
      URLNormalizer.normalized("https://example.com:8443/a"), "https://example.com:8443/a")
    XCTAssertEqual(URLNormalizer.host("https://EXAMPLE.com/a"), "example.com")
    XCTAssertNil(URLNormalizer.normalized("file:///tmp/example"))
    XCTAssertNil(URLNormalizer.normalized("https:///"))
  }
}
