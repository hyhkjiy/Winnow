import AppKit
import ApplicationServices

struct WorkNavigationOrigin {
  let processIdentifier: pid_t
  let bundleIdentifier: String?
  let launchDate: Date?
  let window: WindowItem?

  @MainActor
  static func capture() -> WorkNavigationOrigin? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    return WorkNavigationOrigin(
      processIdentifier: app.processIdentifier, bundleIdentifier: app.bundleIdentifier,
      launchDate: app.launchDate, window: focusedWindow(in: app))
  }

  @MainActor
  static func focusedWindow(in app: NSRunningApplication) -> WindowItem? {
    let application = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(application, 0.08)
    var value: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value)
        == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    let element = unsafeBitCast(value, to: AXUIElement.self)
    AXUIElementSetMessagingTimeout(element, 0.08)
    let reference = AXWindowReference(element: element)
    let identifier = WindowIdentityBridge().windowServerIdentifier(for: element)
    let identity: WindowIdentity =
      identifier.map {
        .windowServer(processIdentifier: app.processIdentifier, identifier: $0)
      } ?? .accessibility(processIdentifier: app.processIdentifier, token: reference.identityToken)
    return WindowItem(
      processIdentifier: app.processIdentifier, applicationBundleIdentifier: app.bundleIdentifier,
      applicationName: app.localizedName ?? "", title: "", windowServerIdentifier: identifier,
      identity: identity, accessibilityReference: reference)
  }

  func matches(_ candidate: WindowItem) -> Bool {
    guard candidate.processIdentifier == processIdentifier,
      candidate.applicationBundleIdentifier == bundleIdentifier,
      candidate.discoveryFreshness == .fresh, let window
    else { return false }
    if let originalID = window.windowServerIdentifier,
      let currentID = candidate.windowServerIdentifier
    {
      return originalID == currentID
    }
    if let identity = window.identity, candidate.identity == identity { return true }
    guard let original = window.accessibilityReference,
      let current = candidate.accessibilityReference
    else { return false }
    return CFEqual(original.element, current.element)
  }
}

enum WorkWindowReturnResult: Equatable {
  case restored
  case applicationOnly
  case applicationEnded
  case unavailable

  var title: String {
    switch self {
    case .restored: "已返回原窗口"
    case .applicationOnly: "已尝试返回原应用 · 原窗口未确认"
    case .applicationEnded: "原应用已退出，无法返回"
    case .unavailable: "未能返回原窗口"
    }
  }

  var message: String {
    switch self {
    case .restored: "已核对原窗口身份与当前焦点。"
    case .applicationOnly: "原窗口可能已关闭或无法核验，已降级为请求激活原应用；请手动选择窗口。"
    case .applicationEnded: "原应用进程已结束或发生变化，请手动重新打开目标。"
    case .unavailable: "未取得可用的出发窗口，或原应用无法激活，请手动返回。"
    }
  }
}

@MainActor
struct WorkWindowReturn {
  let isOriginalApplication: (WorkNavigationOrigin) -> Bool
  let discover: () async throws -> [WindowItem]
  let activateWindow: (WindowItem) async throws -> Void
  let activateApplication: (WorkNavigationOrigin) -> Bool
  let focusedWindow: () -> WindowItem?
  var waitForFocus: () async -> Void = { try? await Task.sleep(nanoseconds: 50_000_000) }

  static func live(environment: AppEnvironment) -> WorkWindowReturn {
    WorkWindowReturn(
      isOriginalApplication: { origin in
        guard let app = NSRunningApplication(processIdentifier: origin.processIdentifier) else {
          return false
        }
        return !app.isTerminated && app.bundleIdentifier == origin.bundleIdentifier
          && app.launchDate == origin.launchDate
      },
      discover: { try await environment.windowDiscovery.refreshWindowsUsingAccessibilityOnly() },
      activateWindow: { try await environment.windowActivator.activate($0) },
      activateApplication: { origin in
        NSRunningApplication(processIdentifier: origin.processIdentifier)?.activate() == true
      },
      focusedWindow: {
        NSWorkspace.shared.frontmostApplication.flatMap(WorkNavigationOrigin.focusedWindow)
      })
  }

  func restore(_ origin: WorkNavigationOrigin) async -> WorkWindowReturnResult {
    guard isOriginalApplication(origin) else { return .applicationEnded }
    if origin.window != nil,
      let windows = try? await discover(),
      let window = windows.first(where: { origin.matches($0) && $0.accessibilityReference != nil })
    {
      guard isOriginalApplication(origin) else { return .applicationEnded }
      do {
        try await activateWindow(window)
        // The existing activator may silently fall back to app activation. Verify its result.
        for _ in 0..<10 {
          guard isOriginalApplication(origin) else { return .applicationEnded }
          if let focused = focusedWindow(), origin.matches(focused) { return .restored }
          await waitForFocus()
        }
      } catch {
        // Keep the application fallback explicit and observable below.
      }
    }
    guard isOriginalApplication(origin) else { return .applicationEnded }
    return activateApplication(origin) ? .applicationOnly : .unavailable
  }
}
