import CoreGraphics
import CryptoKit
import Foundation

struct BrowserTab: Identifiable, Equatable, Sendable {
  let id: String
  let browserBundleIdentifier: String
  let browserName: String
  let windowIdentifier: Int
  let windowTitle: String
  let title: String
  let url: String
  /// The browser's one-based position, used only after validating Safari's snapshot.
  let index: Int
  let nativeIdentifier: String?
  let windowFrame: CGRect?
  let siblingFingerprint: [String]
  let processIdentifier: pid_t?

  init(
    id: String? = nil,
    browserBundleIdentifier: String,
    browserName: String,
    windowIdentifier: Int,
    windowTitle: String,
    title: String,
    url: String,
    index: Int,
    nativeIdentifier: String? = nil,
    windowFrame: CGRect? = nil,
    siblingFingerprint: [String] = [],
    processIdentifier: pid_t? = nil
  ) {
    self.browserBundleIdentifier = browserBundleIdentifier
    self.browserName = browserName
    self.windowIdentifier = windowIdentifier
    self.windowTitle = windowTitle
    self.title = title
    self.url = url
    self.index = index
    self.nativeIdentifier = nativeIdentifier
    self.windowFrame = windowFrame
    self.siblingFingerprint = siblingFingerprint
    self.processIdentifier = processIdentifier
    let identity = [
      browserBundleIdentifier, processIdentifier.map(String.init) ?? "", String(windowIdentifier),
      nativeIdentifier ?? "\(index):\(Self.fingerprint(title: title, url: url))",
    ].joined(separator: "\u{0}")
    self.id =
      id ?? SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  static func fingerprint(title: String, url: String) -> String {
    "\(title.utf16.count):\(title)\(url)"
  }
}

struct BrowserTabDiscoveryReport: Equatable, Sendable {
  let tabs: [BrowserTab]
  let unavailableBrowsers: [String]

  init(tabs: [BrowserTab] = [], unavailableBrowsers: [String] = []) {
    self.tabs = tabs
    self.unavailableBrowsers = unavailableBrowsers
  }
}
