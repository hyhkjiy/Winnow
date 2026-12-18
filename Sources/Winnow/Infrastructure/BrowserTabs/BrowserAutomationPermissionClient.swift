import AppKit
import ApplicationServices
import Foundation

enum BrowserAutomationAuthorizationStatus: Equatable, Sendable {
  case granted
  case notDetermined
  case denied
  case notRunning
  case notInstalled
  case unavailable
}

struct BrowserAutomationPermissionEntry: Identifiable, Equatable, Sendable {
  let bundleIdentifier: String
  let name: String
  let status: BrowserAutomationAuthorizationStatus

  var id: String { bundleIdentifier }
}

protocol BrowserAutomationPermissionChecking: Sendable {
  func statuses() async -> [BrowserAutomationPermissionEntry]
  func requestAccess(for bundleIdentifier: String) async -> BrowserAutomationAuthorizationStatus
  func openSystemSettings()
}

final class BrowserAutomationPermissionClient: BrowserAutomationPermissionChecking, @unchecked Sendable {
  static let systemSettingsURL = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
  )!

  private let queue = DispatchQueue(
    label: "app.winnow.browser-automation-permission",
    qos: .userInitiated
  )
  private let browsers: [BrowserTabScripts.Browser]
  private let runningBundleIdentifiers: @Sendable () async -> Set<String>
  private let isInstalled: @Sendable (String) -> Bool
  private let determinePermission: @Sendable (String, Bool) -> OSStatus
  private let openURL: @Sendable (URL) -> Void

  init(
    browsers: [BrowserTabScripts.Browser] = BrowserTabScripts.supportedBrowsers,
    runningBundleIdentifiers: @escaping @Sendable () async -> Set<String> = {
      await MainActor.run {
        Set(
          NSWorkspace.shared.runningApplications.compactMap {
            $0.isTerminated ? nil : $0.bundleIdentifier
          }
        )
      }
    },
    isInstalled: @escaping @Sendable (String) -> Bool = {
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
    },
    determinePermission: @escaping @Sendable (String, Bool) -> OSStatus = {
      BrowserAutomationPermissionClient.determineSystemPermission(
        bundleIdentifier: $0,
        askUserIfNeeded: $1
      )
    },
    openURL: @escaping @Sendable (URL) -> Void = { url in
      Task { @MainActor in
        NSWorkspace.shared.open(url)
      }
    }
  ) {
    self.browsers = browsers
    self.runningBundleIdentifiers = runningBundleIdentifiers
    self.isInstalled = isInstalled
    self.determinePermission = determinePermission
    self.openURL = openURL
  }

  static func determineSystemPermission(bundleIdentifier: String, askUserIfNeeded: Bool) -> OSStatus {
    let descriptor = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
    guard let aeDesc = descriptor.aeDesc else {
      return OSStatus(paramErr)
    }
    return AEDeterminePermissionToAutomateTarget(
      aeDesc,
      AEEventClass(typeWildCard),
      AEEventID(typeWildCard),
      askUserIfNeeded
    )
  }

  static func mapStatus(_ status: OSStatus, isInstalled: Bool) -> BrowserAutomationAuthorizationStatus {
    switch status {
    case noErr:
      return .granted
    case OSStatus(errAEEventWouldRequireUserConsent):
      return .notDetermined
    case OSStatus(errAEEventNotPermitted):
      return .denied
    case OSStatus(procNotFound):
      return isInstalled ? .notRunning : .notInstalled
    default:
      return .unavailable
    }
  }

  func statuses() async -> [BrowserAutomationPermissionEntry] {
    let running = await runningBundleIdentifiers()
    return await withCheckedContinuation { continuation in
      queue.async { [self] in
        let entries = browsers.map { browser in
          let installed = isInstalled(browser.bundleIdentifier)
          let status: BrowserAutomationAuthorizationStatus
          if running.contains(browser.bundleIdentifier) {
            let osStatus = determinePermission(browser.bundleIdentifier, false)
            status = Self.mapStatus(osStatus, isInstalled: installed)
          } else {
            status = installed ? .notRunning : .notInstalled
          }
          return BrowserAutomationPermissionEntry(
            bundleIdentifier: browser.bundleIdentifier,
            name: browser.name,
            status: status
          )
        }
        continuation.resume(returning: entries)
      }
    }
  }

  func requestAccess(for bundleIdentifier: String) async -> BrowserAutomationAuthorizationStatus {
    let running = await runningBundleIdentifiers()
    return await withCheckedContinuation { continuation in
      queue.async { [self] in
        let installed = isInstalled(bundleIdentifier)
        let status: BrowserAutomationAuthorizationStatus
        if running.contains(bundleIdentifier) {
          let osStatus = determinePermission(bundleIdentifier, true)
          status = Self.mapStatus(osStatus, isInstalled: installed)
        } else {
          status = installed ? .notRunning : .notInstalled
        }
        continuation.resume(returning: status)
      }
    }
  }

  func openSystemSettings() {
    openURL(Self.systemSettingsURL)
  }
}
