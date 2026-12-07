import AppKit
import Foundation

protocol BrowserTabClient: Sendable {
  func discoverTabs() async -> BrowserTabDiscoveryReport
  func activate(_ tab: BrowserTab) async throws
  func close(_ tab: BrowserTab) async throws
}

enum BrowserTabError: Error, Equatable, LocalizedError {
  case unavailable
  case permissionDenied
  case timedOut
  case changed
  case ambiguous
  case failed

  var errorDescription: String? {
    switch self {
    case .unavailable: return "浏览器未运行或标签页已不存在。"
    case .permissionDenied: return "请在系统设置的“隐私与安全性 → 自动化”中允许 Winnow 控制浏览器。"
    case .timedOut: return "浏览器响应超时，请稍后重试。"
    case .changed: return "标签页已发生变化，请刷新后重试。"
    case .ambiguous: return "无法唯一确认这个标签页，请在浏览器中操作。"
    case .failed: return "暂时无法访问浏览器标签页，请刷新后重试。"
    }
  }
}

/// All browser Apple Events are issued only when these methods are explicitly called.
/// Discovery never launches browsers and preserves results from browsers that respond.
final class AppleScriptBrowserTabClient: BrowserTabClient, Sendable {
  typealias RunningBrowsers = @Sendable () async -> Set<String>

  private let runner: any BrowserTabScriptRunning
  private let runningBrowsers: RunningBrowsers
  private let processIdentifiers: @Sendable () async -> [String: pid_t]

  init(
    runner: any BrowserTabScriptRunning = BrowserTabScriptRunner(),
    runningBrowsers: @escaping RunningBrowsers = {
      await MainActor.run {
        Set(
          NSWorkspace.shared.runningApplications.compactMap {
            $0.isTerminated ? nil : $0.bundleIdentifier
          })
      }
    },
    processIdentifiers: @escaping @Sendable () async -> [String: pid_t] = {
      await MainActor.run {
        var result: [String: pid_t] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
          if let bundle = app.bundleIdentifier { result[bundle] = app.processIdentifier }
        }
        return result
      }
    }
  ) {
    self.runner = runner
    self.runningBrowsers = runningBrowsers
    self.processIdentifiers = processIdentifiers
  }

  func discoverTabs() async -> BrowserTabDiscoveryReport {
    let running = await runningBrowsers()
    let processes = await processIdentifiers()
    var tabs: [BrowserTab] = []
    var unavailable: [String] = []
    for browser in BrowserTabScripts.supportedBrowsers
    where running.contains(browser.bundleIdentifier) {
      do {
        guard let processIdentifier = processes[browser.bundleIdentifier] else {
          throw BrowserTabError.unavailable
        }
        try Task.checkCancellation()
        let output = try await runner.execute(
          BrowserTabScripts.discovery(
            browser: browser, processIdentifier: processIdentifier
          ))
        let payload = try JSONDecoder().decode(BrowserScriptResponse.self, from: Data(output.utf8))
        try payload.checkError()
        guard let windows = payload.windows else { throw BrowserTabError.failed }
        for window in windows {
          let fingerprints = window.tabs.map {
            BrowserTab.fingerprint(title: $0.title, url: $0.url)
          }
          for (position, tab) in window.tabs.enumerated() {
            if browser.dialect == .chromium && tab.nativeIdentifier == nil { continue }
            tabs.append(
              BrowserTab(
                browserBundleIdentifier: browser.bundleIdentifier,
                browserName: browser.name,
                windowIdentifier: window.id,
                windowTitle: window.title,
                title: tab.title,
                url: tab.url,
                index: position + 1,
                nativeIdentifier: tab.nativeIdentifier,
                windowFrame: window.frame,
                siblingFingerprint: fingerprints,
                processIdentifier: processIdentifier
              ))
          }
        }
      } catch {
        unavailable.append(browser.name)
      }
    }
    return BrowserTabDiscoveryReport(tabs: tabs, unavailableBrowsers: unavailable)
  }

  func activate(_ tab: BrowserTab) async throws {
    try await perform(.activate, on: tab)
  }

  func close(_ tab: BrowserTab) async throws {
    try await perform(.close, on: tab)
  }

  private func perform(_ action: BrowserTabScripts.Action, on tab: BrowserTab) async throws {
    guard
      let browser = BrowserTabScripts.supportedBrowsers.first(where: {
        $0.bundleIdentifier == tab.browserBundleIdentifier
      }), await runningBrowsers().contains(browser.bundleIdentifier)
    else {
      throw BrowserTabError.unavailable
    }
    guard let processIdentifier = tab.processIdentifier,
      await processIdentifiers()[browser.bundleIdentifier] == processIdentifier
    else { throw BrowserTabError.changed }
    if browser.dialect == .chromium {
      guard let nativeIdentifier = tab.nativeIdentifier, Int(nativeIdentifier) != nil else {
        throw BrowserTabError.ambiguous
      }
    } else {
      let fingerprint = BrowserTab.fingerprint(title: tab.title, url: tab.url)
      guard tab.index > 0, tab.index <= tab.siblingFingerprint.count,
        tab.siblingFingerprint[tab.index - 1] == fingerprint
      else { throw BrowserTabError.changed }
      guard tab.siblingFingerprint.filter({ $0 == fingerprint }).count == 1 else {
        throw BrowserTabError.ambiguous
      }
    }
    try Task.checkCancellation()
    let output = try await runner.execute(
      BrowserTabScripts.action(action, browser: browser, tab: tab))
    let response = try JSONDecoder().decode(BrowserScriptResponse.self, from: Data(output.utf8))
    try response.checkError()
    guard response.ok == true else { throw BrowserTabError.failed }
  }
}

private struct BrowserScriptResponse: Decodable {
  let ok: Bool?
  let error: String?
  let windows: [BrowserScriptWindow]?

  func checkError() throws {
    switch error {
    case nil: return
    case "permission": throw BrowserTabError.permissionDenied
    case "unavailable": throw BrowserTabError.unavailable
    case "changed": throw BrowserTabError.changed
    case "ambiguous": throw BrowserTabError.ambiguous
    default: throw BrowserTabError.failed
    }
  }
}

private struct BrowserScriptWindow: Decodable {
  let id: Int
  let title: String
  let bounds: [Double]?
  let tabs: [BrowserScriptTab]

  var frame: CGRect? {
    guard let bounds, bounds.count == 4, bounds.allSatisfy(\.isFinite),
      bounds[2] > 0, bounds[3] > 0
    else { return nil }
    return CGRect(x: bounds[0], y: bounds[1], width: bounds[2], height: bounds[3])
  }
}

private struct BrowserScriptTab: Decodable {
  let title: String
  let url: String
  let nativeIdentifier: String?
}
