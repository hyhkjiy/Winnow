import AppKit

/// Read-only verification under the signed app's Automation identity.
/// Reports counts only: never persist browsing titles, URLs, or tab identifiers.
@MainActor
enum BrowserTabDiagnostics {
  static func writeReport(
    to url: URL,
    client: any BrowserTabClient = AppleScriptBrowserTabClient()
  ) async throws -> Bool {
    let start = ProcessInfo.processInfo.systemUptime
    let report = await client.discoverTabs()
    let groups = Dictionary(grouping: report.tabs, by: \.browserBundleIdentifier)
    let succeeded = report.unavailableBrowsers.isEmpty
    let data = try JSONSerialization.data(
      withJSONObject: [
        "status": succeeded ? "passed" : "partial",
        "tabCount": report.tabs.count,
        "browserTabCounts": groups.mapValues(\.count),
        "unavailableBrowsers": report.unavailableBrowsers,
        "elapsedMilliseconds": (ProcessInfo.processInfo.systemUptime - start) * 1000,
        "executable": Bundle.main.executablePath ?? "unknown",
      ], options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url, options: .atomic)
    return succeeded
  }
}
