import Foundation
import XCTest

@testable import Winnow

final class BrowserTabDiagnosticsTests: XCTestCase {
  func testDiagnosticReportsPartialWithoutPersistingBrowsingContent() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: url) }
    let tab = BrowserTab(
      browserBundleIdentifier: "com.google.Chrome", browserName: "Google Chrome",
      windowIdentifier: 1, windowTitle: "private-window-title", title: "private-tab-title",
      url: "https://private.example/secret", index: 1, nativeIdentifier: "123")
    let succeeded = try await BrowserTabDiagnostics.writeReport(
      to: url, client: DiagnosticTabs(report: .init(tabs: [tab], unavailableBrowsers: ["Safari"])))
    XCTAssertFalse(succeeded)
    let data = try Data(contentsOf: url)
    let text = String(decoding: data, as: UTF8.self)
    XCTAssertFalse(text.contains("private"))
    let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(report["status"] as? String, "partial")
    XCTAssertEqual(report["tabCount"] as? Int, 1)
    XCTAssertEqual(report["unavailableBrowsers"] as? [String], ["Safari"])
  }
}

private struct DiagnosticTabs: BrowserTabClient {
  let report: BrowserTabDiscoveryReport
  func discoverTabs() async -> BrowserTabDiscoveryReport { report }
  func activate(_ tab: BrowserTab) async throws { XCTFail("Diagnostics must be read-only") }
  func close(_ tab: BrowserTab) async throws { XCTFail("Diagnostics must be read-only") }
}
